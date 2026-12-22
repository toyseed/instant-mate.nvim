local T = _G.IMTest
local adapters = require("instant-mate.adapters")
local im = require("instant-mate")
local preview = require("instant-mate.preview")

local function make_mock_adapter()
  local calls = { last_callbacks = nil }
  local adapter = {
    name = "mockpreview",
    display_name = "MockPreview",
    binary = "mock-preview",
    is_available = function()
      return true
    end,
    create_session = function()
      return {
        send = function(_, _, cb)
          calls.last_callbacks = cb
        end,
        cancel = function() end,
        close = function() end,
      }
    end,
  }
  return adapter, calls
end

T.test("preview.find_turn_index resolves the active ## You turn from cursor line", function()
  local lines = {
    "## You",
    "First question",
    "",
    "## Antigravity",
    "First answer",
    "",
    "## You",
    "Second question",
    "",
    "## Antigravity",
    "```mermaid",
    "flowchart LR",
    "  A --> B",
    "```",
  }

  T.assert_eq(preview.find_turn_index(lines, 1), 1)
  T.assert_eq(preview.find_turn_index(lines, 5), 1)
  T.assert_eq(preview.find_turn_index(lines, 7), 2)
  T.assert_eq(preview.find_turn_index(lines, 12), 2)
  T.assert_eq(preview.find_turn_index({ "plain text" }, 1), nil)
end)

T.test("preview.build_html safely escapes script tags and embeds markdown, mermaid, and turn metadata", function()
  local md = table.concat({
    "## You",
    "Draw a diagram with </script><!-- test -->",
    "",
    "## Antigravity",
    "```mermaid",
    "flowchart TD",
    "  A[Start] --> B[End]",
    "```",
  }, "\n")

  local html = preview.build_html({
    markdown = md,
    agent_label = "agy:gemini",
    context_label = "src/app.lua:10",
    active_turn = 2,
  })

  T.assert_match(html, "<!DOCTYPE html>")
  T.assert_match(html, "mermaid%.min%.js")
  T.assert_match(html, "marked%.min%.js")
  T.assert_match(html, "purify%.min%.js")
  T.assert_match(html, "agy:gemini")
  T.assert_match(html, "src/app%.lua:10")
  -- Raw `</script>` inside embedded JSON must be escaped as `<\/script>`
  T.assert_match(html, "<\\/script>")
  T.assert_match(html, '"active_turn":2')
end)

T.test("preview.open writes temp HTML, invokes opener, and go keymap is bound on panel buffers", function()
  im.close()
  vim.cmd("silent! only!")
  vim.cmd("enew!")
  vim.o.columns = 160
  vim.o.lines = 40

  local mock, calls = make_mock_adapter()
  adapters.register(mock)
  im.setup({
    default_agent = "mockpreview",
    persist_selection = false,
  })

  local sess = im.toggle()
  local out_maps = vim.api.nvim_buf_get_keymap(sess.ui.output_buf, "n")
  local in_maps = vim.api.nvim_buf_get_keymap(sess.ui.input_buf, "n")

  local function has_lhs(maps, lhs)
    for _, m in ipairs(maps) do
      if m.lhs == lhs then
        return true
      end
    end
    return false
  end

  T.assert_true(has_lhs(out_maps, "go"), "go mapped in output pane")
  T.assert_true(has_lhs(in_maps, "go"), "go mapped in input pane")
  T.assert_false(has_lhs(out_maps, "gp"), "gp left unmapped to avoid goto-preview conflict")

  -- Empty buffer returns false cleanly
  local opened_paths = {}
  local ok_empty = im.open_preview({
    opener = function(p)
      table.insert(opened_paths, p)
      return true
    end,
  })
  T.assert_false(ok_empty, "does not open empty preview")
  T.assert_eq(#opened_paths, 0)

  -- Submit two turns with a mermaid diagram on turn 2
  sess:submit("Turn 1 question")
  calls.last_callbacks.on_text_delta("Turn 1 answer")
  calls.last_callbacks.on_done()

  sess:submit("Turn 2 diagram")
  calls.last_callbacks.on_text_delta("```mermaid\nflowchart LR\n  A --> B\n```")
  calls.last_callbacks.on_done()

  -- Position cursor near the end (turn 2) and invoke open_preview
  local last_line = vim.api.nvim_buf_line_count(sess.ui.output_buf)
  vim.api.nvim_win_set_cursor(sess.ui.output_win, { last_line, 0 })

  local ok_open, path = im.open_preview({
    opener = function(p)
      table.insert(opened_paths, p)
      return true
    end,
  })
  T.assert_true(ok_open, "preview opened successfully")
  T.assert_eq(#opened_paths, 1)
  T.assert_eq(opened_paths[1], path)
  T.assert_eq(vim.fn.filereadable(path), 1, "preview HTML file written to disk")

  local content = table.concat(vim.fn.readfile(path), "\n")
  T.assert_match(content, "Turn 1 answer")
  T.assert_match(content, "flowchart LR")
  T.assert_match(content, '"active_turn":2')

  preview.cleanup()
  T.assert_eq(vim.fn.filereadable(path), 0, "cleanup removes temporary preview directory")

  im.close()
  adapters.reset_defaults()
end)
