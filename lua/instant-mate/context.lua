local config = require("instant-mate.config")

local M = {}

local ROOT_MARKERS = { ".git", "package.json", "pyproject.toml", "Cargo.toml", "go.mod" }

local SEVERITY_NAMES = {
  [vim.diagnostic.severity.ERROR] = "ERROR",
  [vim.diagnostic.severity.WARN] = "WARN",
  [vim.diagnostic.severity.INFO] = "INFO",
  [vim.diagnostic.severity.HINT] = "HINT",
}

---@class InstantMateSelection
---@field start_line integer
---@field end_line integer
---@field text string

---@class InstantMateDiagnostic
---@field line integer
---@field severity string
---@field message string
---@field source? string

---@class InstantMateContext
---@field bufnr integer
---@field cwd string
---@field abs_path? string
---@field file_path string
---@field filetype string
---@field cursor_line integer
---@field selection? InstantMateSelection
---@field around_lines? { start_line: integer, end_line: integer, text: string }
---@field diagnostics InstantMateDiagnostic[]

---@param path string
---@return string
local function normalize_path(path)
  return (path:gsub("/+$", ""))
end

---@param bufnr integer
---@param abs_path? string
---@return string
function M.detect_cwd(bufnr, abs_path)
  if vim.fs and vim.fs.root then
    local root = vim.fs.root(bufnr, ROOT_MARKERS)
    if root and root ~= "" then
      return normalize_path(root)
    end
  end

  if abs_path and abs_path ~= "" then
    local dir = vim.fs.dirname(abs_path)
    if dir and dir ~= "" then
      return normalize_path(dir)
    end
  end

  return normalize_path(vim.fn.getcwd())
end

---@param abs_path? string
---@param cwd string
---@return string
function M.to_display_path(abs_path, cwd)
  if not abs_path or abs_path == "" then
    return "[No Name]"
  end

  local uv = vim.uv or vim.loop
  local real_abs = (uv and uv.fs_realpath(abs_path)) or abs_path
  local real_cwd = (uv and uv.fs_realpath(cwd)) or cwd

  local norm_abs = normalize_path(vim.fs.normalize(real_abs))
  local norm_cwd = normalize_path(vim.fs.normalize(real_cwd))
  local prefix = norm_cwd .. "/"
  if norm_abs:sub(1, #prefix) == prefix then
    return norm_abs:sub(#prefix + 1)
  end
  if norm_abs == norm_cwd then
    return vim.fs.basename(norm_abs)
  end
  return normalize_path(vim.fs.normalize(abs_path))
end

---@param bufnr integer
---@param start_line integer
---@param end_line integer
---@param start_col? integer
---@param end_col? integer
---@param visual_mode? string
---@return InstantMateSelection?
local function extract_selection(bufnr, start_line, end_line, start_col, end_col, visual_mode)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if line_count == 0 then
    return nil
  end

  if start_line > end_line then
    start_line, end_line = end_line, start_line
    start_col, end_col = end_col, start_col
  end

  start_line = math.max(1, math.min(start_line, line_count))
  end_line = math.max(1, math.min(end_line, line_count))

  local lines = vim.api.nvim_buf_get_lines(bufnr, start_line - 1, end_line, false)
  if #lines == 0 then
    return nil
  end

  if visual_mode == "v" and start_col and end_col then
    if start_line == end_line then
      local c1 = math.min(start_col, end_col)
      local c2 = math.max(start_col, end_col)
      lines[1] = lines[1]:sub(c1, c2)
    else
      lines[1] = lines[1]:sub(start_col)
      lines[#lines] = lines[#lines]:sub(1, end_col)
    end
  elseif visual_mode == "\22" and start_col and end_col then
    local c1 = math.min(start_col, end_col)
    local c2 = math.max(start_col, end_col)
    for i = 1, #lines do
      lines[i] = lines[i]:sub(c1, c2)
    end
  end

  return {
    start_line = start_line,
    end_line = end_line,
    text = table.concat(lines, "\n"),
  }
end

---@param bufnr integer
---@param start_line integer 1-based inclusive
---@param end_line integer 1-based inclusive
---@return InstantMateDiagnostic[]
local function collect_diagnostics(bufnr, start_line, end_line)
  local raw = vim.diagnostic.get(bufnr)
  local out = {}
  for _, d in ipairs(raw) do
    local lnum = (d.lnum or 0) + 1
    local end_lnum = (d.end_lnum or d.lnum or 0) + 1
    if end_lnum >= start_line and lnum <= end_line then
      table.insert(out, {
        line = lnum,
        severity = SEVERITY_NAMES[d.severity] or "INFO",
        message = (d.message or ""):gsub("\n", " "),
        source = d.source,
      })
    end
  end
  table.sort(out, function(a, b)
    return a.line < b.line
  end)
  return out
end

---@param mode? string
---@return boolean
function M.is_visual_mode(mode)
  local m = mode or vim.api.nvim_get_mode().mode
  return m == "v" or m == "V" or m == "\22" or m == "vs" or m == "Vs" or m == "\22s"
end

---@param winid? integer
---@return boolean
function M.is_trackable_win(winid)
  if not winid or not vim.api.nvim_win_is_valid(winid) then
    return false
  end
  local win_cfg = vim.api.nvim_win_get_config(winid)
  if win_cfg and win_cfg.relative and win_cfg.relative ~= "" then
    return false
  end
  local bufnr = vim.api.nvim_win_get_buf(winid)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local bt = vim.bo[bufnr].buftype or ""
  return bt == ""
end

---Lightweight location label for frequent events (CursorMoved / BufEnter / ModeChanged)
---without reading surrounding code or diagnostics on every keystroke.
---@param winid integer
---@param cwd_override? string
---@return string
function M.capture_label(winid, cwd_override)
  if not winid or not vim.api.nvim_win_is_valid(winid) then
    return ""
  end
  local bufnr = vim.api.nvim_win_get_buf(winid)
  local abs_path = vim.api.nvim_buf_get_name(bufnr)
  if abs_path == "" then
    abs_path = nil
  end

  local cwd = cwd_override or M.detect_cwd(bufnr, abs_path)
  local file_path = M.to_display_path(abs_path, cwd)
  local cursor_line = (vim.api.nvim_win_get_cursor(winid)[1]) or 1

  local ctx_cfg = config.get().context
  if ctx_cfg.include_selection and winid == vim.api.nvim_get_current_win() and M.is_visual_mode() then
    local vpos = vim.fn.getpos("v")
    local cpos = vim.fn.getpos(".")
    local s_line, e_line = vpos[2], cpos[2]
    if s_line > 0 and e_line > 0 then
      if s_line > e_line then
        s_line, e_line = e_line, s_line
      end
      if s_line == e_line then
        return string.format("%s:%d", file_path, s_line)
      end
      return string.format("%s:%d-%d", file_path, s_line, e_line)
    end
  end

  return string.format("%s:%d", file_path, cursor_line)
end

---@param ctx? InstantMateContext
---@return string
function M.signature(ctx)
  if not ctx then
    return ""
  end
  local id = ctx.abs_path or ctx.file_path or tostring(ctx.bufnr or "")
  if ctx.selection then
    return string.format("sel:%s:%d-%d:%s", id, ctx.selection.start_line, ctx.selection.end_line, ctx.selection.text or "")
  end
  return string.format("cur:%s:%d", id, ctx.cursor_line or 0)
end

---@param opts? { winid?: integer, bufnr?: integer, range?: { start_line: integer, end_line: integer }, visual?: boolean }
---@return InstantMateContext
function M.capture(opts)
  opts = opts or {}
  local ctx_cfg = config.get().context

  local winid = opts.winid or vim.api.nvim_get_current_win()
  local bufnr = opts.bufnr or vim.api.nvim_win_get_buf(winid)
  local abs_path = vim.api.nvim_buf_get_name(bufnr)
  if abs_path == "" then
    abs_path = nil
  end

  local cwd = M.detect_cwd(bufnr, abs_path)
  local file_path = M.to_display_path(abs_path, cwd)
  local filetype = vim.bo[bufnr].filetype or ""

  local cursor = vim.api.nvim_win_get_cursor(winid)
  local cursor_line = cursor[1] or 1

  local selection = nil
  if ctx_cfg.include_selection then
    if opts.range and opts.range.start_line and opts.range.end_line then
      selection = extract_selection(bufnr, opts.range.start_line, opts.range.end_line)
    else
      local mode = vim.api.nvim_get_mode().mode
      if opts.visual or M.is_visual_mode(mode) then
        local vpos = vim.fn.getpos("v")
        local cpos = vim.fn.getpos(".")
        local s_line, s_col = vpos[2], vpos[3]
        local e_line, e_col = cpos[2], cpos[3]
        if s_line > 0 and e_line > 0 then
          local short_mode = mode:sub(1, 1)
          selection = extract_selection(bufnr, s_line, e_line, s_col, e_col, short_mode)
        end
      end
    end
  end

  local around_lines = nil
  if not selection and ctx_cfg.around_cursor_lines and ctx_cfg.around_cursor_lines > 0 then
    local line_count = vim.api.nvim_buf_line_count(bufnr)
    if line_count > 0 then
      local s_line = math.max(1, cursor_line - ctx_cfg.around_cursor_lines)
      local e_line = math.min(line_count, cursor_line + ctx_cfg.around_cursor_lines)
      local lines = vim.api.nvim_buf_get_lines(bufnr, s_line - 1, e_line, false)
      local has_content = false
      for _, line in ipairs(lines) do
        if line ~= "" then
          has_content = true
          break
        end
      end
      if has_content then
        around_lines = {
          start_line = s_line,
          end_line = e_line,
          text = table.concat(lines, "\n"),
        }
      end
    end
  end

  local diagnostics = {}
  if ctx_cfg.include_diagnostics then
    local diag_start = selection and selection.start_line or cursor_line
    local diag_end = selection and selection.end_line or cursor_line
    if not selection and around_lines then
      diag_start = around_lines.start_line
      diag_end = around_lines.end_line
    end
    diagnostics = collect_diagnostics(bufnr, diag_start, diag_end)
  end

  return {
    bufnr = bufnr,
    cwd = cwd,
    abs_path = abs_path,
    file_path = file_path,
    filetype = filetype,
    cursor_line = cursor_line,
    selection = selection,
    around_lines = around_lines,
    diagnostics = diagnostics,
  }
end

---@param ctx? InstantMateContext
---@return string
function M.format_label(ctx)
  if not ctx then
    return ""
  end
  local path = ctx.file_path or "[No Name]"
  if ctx.selection then
    if ctx.selection.start_line == ctx.selection.end_line then
      return string.format("%s:%d", path, ctx.selection.start_line)
    end
    return string.format("%s:%d-%d", path, ctx.selection.start_line, ctx.selection.end_line)
  end
  if ctx.cursor_line then
    return string.format("%s:%d", path, ctx.cursor_line)
  end
  return path
end

M.READONLY_INSTRUCTION =
  "This session is strictly read-only. Do not attempt to edit/write files, request plan approval, or run mutating shell commands. If code changes are helpful, show them directly in your response."

---@param ctx? InstantMateContext
---@param question string
---@param opts? { followup_attachment?: boolean }
---@return string
function M.format_prompt(ctx, question, opts)
  opts = opts or {}
  if not ctx then
    return question
  end

  local cfg = config.get()
  local ctx_cfg = cfg.context
  local parts = {}

  if not opts.followup_attachment and cfg.permission_mode ~= "edit" then
    table.insert(parts, "[Mode: Read-Only Q&A]")
    table.insert(parts, M.READONLY_INSTRUCTION)
    table.insert(parts, "")
  end

  table.insert(parts, opts.followup_attachment and "[Additional Editor Context]" or "[Editor Context]")

  if ctx_cfg.always_include_filepath then
    table.insert(parts, "- File: " .. (ctx.file_path or "[No Name]"))
    if ctx.abs_path and ctx.abs_path ~= ctx.file_path then
      table.insert(parts, "- Absolute Path: " .. ctx.abs_path)
    end
  end

  if ctx.selection then
    table.insert(parts, string.format("- Selected Lines: %d-%d", ctx.selection.start_line, ctx.selection.end_line))
  elseif ctx.cursor_line then
    table.insert(parts, string.format("- Cursor Line: %d", ctx.cursor_line))
  end

  if ctx.filetype and ctx.filetype ~= "" then
    table.insert(parts, "- Language: " .. ctx.filetype)
  end

  local lang = ctx.filetype or ""
  if ctx.selection and ctx.selection.text ~= "" then
    table.insert(parts, "")
    table.insert(parts, "```" .. lang)
    table.insert(parts, ctx.selection.text)
    table.insert(parts, "```")
  elseif ctx.around_lines and ctx.around_lines.text ~= "" then
    table.insert(parts, string.format("- Context Lines: %d-%d", ctx.around_lines.start_line, ctx.around_lines.end_line))
    table.insert(parts, "")
    table.insert(parts, "```" .. lang)
    table.insert(parts, ctx.around_lines.text)
    table.insert(parts, "```")
  end

  if ctx.diagnostics and #ctx.diagnostics > 0 then
    table.insert(parts, "")
    table.insert(parts, "[Diagnostics]")
    for _, d in ipairs(ctx.diagnostics) do
      local src = d.source and (" (" .. d.source .. ")") or ""
      table.insert(parts, string.format("- Line %d [%s]%s: %s", d.line, d.severity, src, d.message))
    end
  end

  table.insert(parts, "")
  table.insert(parts, "[User Question]")
  table.insert(parts, question)

  return table.concat(parts, "\n")
end

return M
