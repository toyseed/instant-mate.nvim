local T = _G.IMTest
local config = require("instant-mate.config")
local context = require("instant-mate.context")

local function create_temp_project()
  local root = vim.fn.tempname()
  vim.fn.mkdir(root .. "/.git", "p")
  vim.fn.mkdir(root .. "/src", "p")
  local file = root .. "/src/auth.lua"
  vim.fn.writefile({
    "local M = {}",
    "function M.refresh()",
    "  local token = nil",
    "  return token",
    "end",
    "return M",
  }, file)
  return root, file
end

T.test("context capture in Normal mode includes relative path, cursor line, around lines, and diagnostics", function()
  config.reset()
  local root, file = create_temp_project()

  vim.cmd("enew!")
  vim.cmd("edit " .. vim.fn.fnameescape(file))
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].filetype = "lua"
  vim.api.nvim_win_set_cursor(win, { 3, 2 })

  local ns = vim.api.nvim_create_namespace("im_test_diag")
  vim.diagnostic.set(ns, buf, {
    {
      lnum = 2, -- 0-based -> line 3
      col = 2,
      severity = vim.diagnostic.severity.WARN,
      message = "Unused local variable token",
      source = "lua_ls",
    },
  })

  local ctx = context.capture({ winid = win, bufnr = buf })
  T.assert_eq(ctx.file_path, "src/auth.lua")
  local expected_root = vim.fs.normalize((vim.uv or vim.loop).fs_realpath(root) or root)
  T.assert_eq(ctx.cwd, expected_root)
  T.assert_eq(ctx.cursor_line, 3)
  T.assert_eq(ctx.selection, nil)
  T.assert_true(ctx.around_lines ~= nil, "around_lines captured")
  T.assert_eq(ctx.around_lines.start_line, 1)
  T.assert_eq(ctx.around_lines.end_line, 6)
  T.assert_eq(#ctx.diagnostics, 1)
  T.assert_eq(ctx.diagnostics[1].line, 3)
  T.assert_eq(ctx.diagnostics[1].severity, "WARN")
  T.assert_eq(context.format_label(ctx), "src/auth.lua:3")

  local prompt = context.format_prompt(ctx, "Is there a bug?")
  T.assert_match(prompt, "%[Editor Context%]")
  T.assert_match(prompt, "%- File: src/auth%.lua")
  T.assert_match(prompt, "%- Cursor Line: 3")
  T.assert_match(prompt, "%[Diagnostics%]")
  T.assert_match(prompt, "Unused local variable token")
  T.assert_match(prompt, "%[User Question%]\nIs there a bug%?")

  vim.diagnostic.reset(ns, buf)
  vim.cmd("bwipeout!")
  vim.fn.delete(root, "rf")
end)

T.test("context capture with Visual range includes start/end lines and selected code", function()
  config.reset()
  local root, file = create_temp_project()

  vim.cmd("enew!")
  vim.cmd("edit " .. vim.fn.fnameescape(file))
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].filetype = "lua"

  local ctx = context.capture({
    winid = win,
    bufnr = buf,
    range = { start_line = 2, end_line = 5 },
  })
  T.assert_eq(ctx.file_path, "src/auth.lua")
  T.assert_true(ctx.selection ~= nil, "selection captured")
  T.assert_eq(ctx.selection.start_line, 2)
  T.assert_eq(ctx.selection.end_line, 5)
  T.assert_eq(ctx.selection.text, "function M.refresh()\n  local token = nil\n  return token\nend")
  T.assert_eq(ctx.around_lines, nil)
  T.assert_eq(context.format_label(ctx), "src/auth.lua:2-5")

  local prompt = context.format_prompt(ctx, "Explain this function")
  T.assert_match(prompt, "%- File: src/auth%.lua")
  T.assert_match(prompt, "%- Selected Lines: 2%-5")
  T.assert_match(prompt, "```lua\nfunction M%.refresh%(%)")
  T.assert_match(prompt, "%[User Question%]\nExplain this function")

  local followup = context.format_prompt(ctx, "Compare with previous", { followup_attachment = true })
  T.assert_match(followup, "%[Additional Editor Context%]")

  vim.cmd("bwipeout!")
  vim.fn.delete(root, "rf")
end)

T.test("context capture in live Visual Line mode extracts exact lines", function()
  config.reset()
  local root, file = create_temp_project()

  vim.cmd("enew!")
  vim.cmd("edit " .. vim.fn.fnameescape(file))
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_cursor(win, { 2, 0 })
  -- Enter Visual Line mode and extend to line 4
  vim.cmd("normal! V2j")
  T.assert_true(context.is_visual_mode(), "should be in visual mode")

  local ctx = context.capture({ winid = win, visual = true })
  local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
  vim.api.nvim_feedkeys(esc, "nx", false)

  T.assert_true(ctx.selection ~= nil, "live visual selection captured")
  T.assert_eq(ctx.selection.start_line, 2)
  T.assert_eq(ctx.selection.end_line, 4)
  T.assert_eq(ctx.selection.text, "function M.refresh()\n  local token = nil\n  return token")

  vim.cmd("bwipeout!")
  vim.fn.delete(root, "rf")
end)

T.test("context capture handles unnamed scratch buffer and external paths", function()
  config.reset()
  vim.cmd("enew!")
  local buf = vim.api.nvim_get_current_buf()
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "hello world" })

  local ctx = context.capture({ winid = win, bufnr = buf })
  T.assert_eq(ctx.file_path, "[No Name]")
  T.assert_eq(ctx.abs_path, nil)
  T.assert_eq(context.format_label(ctx), "[No Name]:1")

  T.assert_eq(context.to_display_path("/etc/hosts", "/tmp/project"), "/etc/hosts")
  T.assert_eq(context.to_display_path("/tmp/project/a/b.lua", "/tmp/project"), "a/b.lua")

  vim.cmd("bwipeout!")
end)

T.test("format_prompt includes Read-Only Q&A mode notice on Turn 1 only in readonly mode", function()
  config.reset()
  local root, file = create_temp_project()

  vim.cmd("enew!")
  vim.cmd("edit " .. vim.fn.fnameescape(file))
  local ctx = context.capture({ winid = vim.api.nvim_get_current_win() })

  -- Turn 1 in readonly mode includes notice
  local p1 = context.format_prompt(ctx, "How should I fix this?")
  T.assert_match(p1, "%[Mode: Read%-Only Q&A%]")
  T.assert_match(p1, "strictly read%-only")

  -- Follow-up attachment omits notice
  local p_follow = context.format_prompt(ctx, "And this?", { followup_attachment = true })
  T.assert_false(p_follow:find("%[Mode: Read%-Only Q&A%]") ~= nil, "omitted on follow-up")

  -- Edit mode omits readonly notice
  config.setup({ permission_mode = "edit" })
  local p_edit = context.format_prompt(ctx, "Fix this")
  T.assert_false(p_edit:find("%[Mode: Read%-Only Q&A%]") ~= nil, "omitted in edit mode")

  config.reset()
  vim.cmd("bwipeout!")
  vim.fn.delete(root, "rf")
end)
