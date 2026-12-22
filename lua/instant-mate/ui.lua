local uv = vim.uv or vim.loop
local preview = require("instant-mate.preview")

local M = {}

local SPINNER_FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

local next_ui_id = 0

---@param s string
---@return string
local function escape_winbar(s)
  return (s:gsub("%%", "%%%%"))
end

---@param s string
---@param max_width integer
---@return string
local function truncate_left(s, max_width)
  if max_width <= 0 then
    return ""
  end
  if vim.fn.strdisplaywidth(s) <= max_width then
    return s
  end
  if max_width == 1 then
    return "…"
  end
  local chars = vim.fn.strcharlen(s)
  local kept = ""
  for i = chars - 1, 0, -1 do
    local ch = vim.fn.strcharpart(s, i, 1)
    local candidate = ch .. kept
    if vim.fn.strdisplaywidth("…" .. candidate) > max_width then
      break
    end
    kept = candidate
  end
  return "…" .. kept
end

---@param win_width integer
---@param close_key string|false
---@return string
function M.format_input_winbar(win_width, close_key)
  local close_hint = (type(close_key) == "string" and close_key ~= "") and (close_key .. "/:q") or ":q"
  local candidates = {
    string.format(" Ask | CR:send  Tab:pane  C-c:stop  %s:close ", close_hint),
    " Ask | CR:send  Tab:pane  C-c:stop  :q:close ",
    " Ask | CR:send  Tab:pane  :q:close ",
    " Ask | CR:send  :q ",
    " Ask ",
  }
  for _, text in ipairs(candidates) do
    if vim.fn.strdisplaywidth(text) <= win_width then
      return escape_winbar(text)
    end
  end
  return " Ask%< "
end

---@param win_width integer
---@param agent_label string
---@param context_label string
---@param status_text string
---@return string
function M.format_output_winbar(win_width, agent_label, context_label, status_text)
  local left = string.format(" instant-mate [%s]", agent_label)
  local right = (status_text ~= "") and (" " .. status_text .. " ") or " "

  if context_label == "" then
    return escape_winbar(left) .. "%=" .. escape_winbar(right)
  end

  local sep = " · "
  local fixed_width = vim.fn.strdisplaywidth(left) + vim.fn.strdisplaywidth(sep) + vim.fn.strdisplaywidth(right)
  local budget = win_width - fixed_width

  if budget >= 8 then
    local ctx = truncate_left(context_label, budget)
    return escape_winbar(left) .. escape_winbar(sep) .. "%<" .. escape_winbar(ctx) .. "%=" .. escape_winbar(right)
  end

  return escape_winbar(left) .. "%=" .. escape_winbar(right)
end

---@param ui_cfg InstantMateUIConfig
---@return integer
function M.calc_width(ui_cfg)
  local cols = vim.o.columns
  local target
  if ui_cfg.width < 1 then
    target = math.floor(cols * ui_cfg.width)
  else
    target = math.floor(ui_cfg.width)
  end
  target = math.max(ui_cfg.min_width, target)
  local max_allowed = math.max(10, cols - 10)
  return math.min(target, max_allowed)
end

---@param raw_path string
---@param cwd? string
---@return string?
local function resolve_existing_file(raw_path, cwd)
  if type(raw_path) ~= "string" or raw_path == "" then
    return nil
  end
  if raw_path:match("^https?://") then
    return nil
  end

  local cleaned = raw_path
  if cleaned:sub(1, 7) == "file://" then
    cleaned = cleaned:sub(8)
  end
  cleaned = cleaned:gsub("%%20", " ")
  if cleaned:sub(1, 2) == "~/" then
    cleaned = vim.fn.expand(cleaned)
  end

  local candidates = {}
  if cleaned:sub(1, 1) == "/" then
    table.insert(candidates, cleaned)
  else
    local rel = cleaned:gsub("^%./", "")
    if type(cwd) == "string" and cwd ~= "" then
      table.insert(candidates, cwd:gsub("/+$", "") .. "/" .. rel)
    end
    local cur_cwd = vim.fn.getcwd()
    if cur_cwd ~= "" and cur_cwd ~= cwd then
      table.insert(candidates, cur_cwd:gsub("/+$", "") .. "/" .. rel)
    end
  end

  for _, candidate in ipairs(candidates) do
    local stat = uv.fs_stat(candidate)
    if stat and stat.type == "file" then
      return uv.fs_realpath(candidate) or vim.fs.normalize(candidate)
    end
  end

  return nil
end

---@param token string
---@param cwd? string
---@return { path: string, line?: integer, col?: integer }?
local function parse_file_token(token, cwd)
  if type(token) ~= "string" or token == "" then
    return nil
  end

  -- Strip surrounding wrappers/punctuation
  local s = token:gsub("^[`\"'(<%[]+", ""):gsub("[`\"')>%],.;]+$", "")
  if s == "" or s:match("^https?://") then
    return nil
  end

  local path_part, line_num, col_num

  -- file:///abs/path.lua#L42-L55 or path.lua#L42
  local p_hash, l_hash = s:match("^(.+)#L(%d+)%-L%d+$")
  if not p_hash then
    p_hash, l_hash = s:match("^(.+)#L(%d+)$")
  end
  if p_hash and l_hash then
    path_part = p_hash
    line_num = tonumber(l_hash)
  else
    -- Strip general markdown heading anchors (e.g. docs/SPEC.md#overview)
    local no_anchor = s:gsub("#[^#]+$", "")
    -- path.lua:42:10
    local p_lc, l_lc, c_lc = no_anchor:match("^(.+):(%d+):(%d+)$")
    if p_lc then
      path_part = p_lc
      line_num = tonumber(l_lc)
      col_num = tonumber(c_lc)
    else
      -- path.lua:42-60 or path.lua:42
      local p_rng, l_rng = no_anchor:match("^(.+):(%d+)%-%d+$")
      if p_rng then
        path_part = p_rng
        line_num = tonumber(l_rng)
      else
        local p_l, l_l = no_anchor:match("^(.+):(%d+)$")
        if p_l then
          path_part = p_l
          line_num = tonumber(l_l)
        else
          path_part = no_anchor
        end
      end
    end
  end

  local resolved = resolve_existing_file(path_part, cwd)
  if not resolved then
    return nil
  end

  return {
    path = resolved,
    line = line_num,
    col = col_num,
  }
end

---Extract a verified existing file reference (`path:line[:col]`, `[text](path#L42)`, etc.) from a line.
---Prefers the candidate under `cursor_col` (0-based), falling back to the first valid reference on the line.
---@param line string
---@param cursor_col? integer 0-based byte column
---@param cwd? string
---@return { path: string, line?: integer, col?: integer }?
function M.extract_file_location(line, cursor_col, cwd)
  if type(line) ~= "string" or line == "" then
    return nil
  end

  local col1 = (cursor_col or 0) + 1
  local candidates = {}

  -- 1. Markdown links: [label](<target with spaces>) or [label](target)
  local pos = 1
  while true do
    local s, e, target = line:find("%[[^%]]*%]%(<([^>]+)>%)", pos)
    if not s then
      break
    end
    local parsed = parse_file_token(target, cwd)
    if parsed then
      parsed.start_idx = s
      parsed.end_idx = e
      table.insert(candidates, parsed)
    end
    pos = e + 1
  end

  pos = 1
  while true do
    local s, e, target = line:find("%[[^%]]*%]%(([^%)%s]+)%)", pos)
    if not s then
      break
    end
    local parsed = parse_file_token(target, cwd)
    if parsed then
      parsed.start_idx = s
      parsed.end_idx = e
      table.insert(candidates, parsed)
    end
    pos = e + 1
  end

  -- 2. Inline whitespace-separated tokens (handles `backticks`, bare paths, (parens), etc.)
  pos = 1
  while true do
    local s, e, tok = line:find("(%S+)", pos)
    if not s then
      break
    end
    local parsed = parse_file_token(tok, cwd)
    if parsed then
      parsed.start_idx = s
      parsed.end_idx = e
      table.insert(candidates, parsed)
    end
    pos = e + 1
  end

  if #candidates == 0 then
    return nil
  end

  for _, c in ipairs(candidates) do
    if col1 >= c.start_idx and col1 <= c.end_idx then
      return { path = c.path, line = c.line, col = c.col }
    end
  end

  local first = candidates[1]
  return { path = first.path, line = first.line, col = first.col }
end

---@param lines string[]
---@param cursor_line integer 1-based
---@return string?
function M.extract_code_block(lines, cursor_line)
  local in_block = false
  local fence_char = nil
  local fence_len = 0
  local start_line = nil

  for i, line in ipairs(lines) do
    if not in_block then
      local fence = line:match("^%s*(```+)") or line:match("^%s*(~~~+)")
      if fence then
        in_block = true
        fence_char = fence:sub(1, 1)
        fence_len = #fence
        start_line = i
      end
    else
      local close_pat = "^%s*(" .. fence_char .. "+)%s*$"
      local close_fence = line:match(close_pat)
      if close_fence and #close_fence >= fence_len then
        local end_line = i
        if cursor_line >= start_line and cursor_line <= end_line then
          local body = {}
          for j = start_line + 1, end_line - 1 do
            table.insert(body, lines[j])
          end
          return table.concat(body, "\n")
        end
        in_block = false
        fence_char = nil
        fence_len = 0
        start_line = nil
      end
    end
  end

  -- Handle unclosed code fence (e.g., mid-stream)
  if in_block and start_line and cursor_line >= start_line then
    local body = {}
    for j = start_line + 1, #lines do
      table.insert(body, lines[j])
    end
    return table.concat(body, "\n")
  end

  return nil
end

---@class InstantMateUI
---@field id integer
---@field cfg InstantMateConfig
---@field origin_win integer
---@field output_buf integer?
---@field output_win integer?
---@field input_buf integer?
---@field input_win integer?
---@field agent_label string
---@field context_label string
---@field status_text string
---@field _spinner_timer userdata?
---@field _spinner_idx integer
---@field _augroup integer?
---@field _closing boolean
---@field _last_block string?
---@field _callbacks table
local UI = {}
UI.__index = UI

---@param opts { cfg: InstantMateConfig, origin_win: integer, agent_label: string, context_label: string, callbacks: table }
---@return InstantMateUI
function M.create(opts)
  next_ui_id = next_ui_id + 1
  local self = setmetatable({
    id = next_ui_id,
    cfg = opts.cfg,
    origin_win = opts.origin_win,
    output_buf = nil,
    output_win = nil,
    input_buf = nil,
    input_win = nil,
    agent_label = opts.agent_label or "agent",
    context_label = opts.context_label or "",
    status_text = "",
    _spinner_timer = nil,
    _spinner_idx = 1,
    _augroup = nil,
    _closing = false,
    _restoring_buf = false,
    _last_block = nil,
    _callbacks = opts.callbacks or {},
  }, UI)

  self:_open_windows()
  self:_setup_keymaps()
  self:_setup_autocmds()
  self:set_output_line_numbers(self.cfg.ui.output_number ~= false)
  self:update_winbars()

  return self
end

function UI:_open_windows()
  local ui_cfg = self.cfg.ui
  local width = M.calc_width(ui_cfg)

  -- Create scratch output buffer
  -- Use a dedicated filetype so external markdown ftplugins/LSPs (e.g. obsidian.nvim,
  -- follow-md-links, marksman) cannot hijack <CR>/gf or open files inside the output pane.
  -- Keep bufhidden = "hide" so a foreign buffer swap can never wipe output_buf before close().
  local out_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[out_buf].buftype = "nofile"
  vim.bo[out_buf].bufhidden = "hide"
  vim.bo[out_buf].swapfile = false
  vim.bo[out_buf].buflisted = false
  vim.bo[out_buf].filetype = "instant-mate-output"
  vim.bo[out_buf].modifiable = false
  local ts_ok = pcall(vim.treesitter.start, out_buf, "markdown")
  if not ts_ok then
    pcall(function()
      vim.bo[out_buf].syntax = "markdown"
    end)
  end

  -- Create scratch input buffer
  local in_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[in_buf].buftype = "nofile"
  vim.bo[in_buf].bufhidden = "hide"
  vim.bo[in_buf].swapfile = false
  vim.bo[in_buf].buflisted = false
  vim.bo[in_buf].filetype = "instant-mate-input"
  vim.bo[in_buf].modifiable = true

  -- Right vertical split (1/3 width)
  vim.cmd("botright vsplit")
  local out_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(out_win, out_buf)
  vim.api.nvim_win_set_width(out_win, width)

  vim.wo[out_win].wrap = true
  vim.wo[out_win].linebreak = true
  vim.wo[out_win].winfixwidth = true
  if vim.fn.exists("+winfixbuf") == 1 then
    vim.wo[out_win].winfixbuf = true
  end
  vim.wo[out_win].number = false
  vim.wo[out_win].relativenumber = false
  vim.wo[out_win].signcolumn = "no"
  vim.wo[out_win].foldcolumn = "0"
  vim.wo[out_win].cursorline = false
  vim.wo[out_win].scrolloff = 0

  -- Horizontal split below for input pane
  vim.cmd("belowright split")
  local in_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(in_win, in_buf)
  vim.api.nvim_win_set_height(in_win, ui_cfg.input_height)

  vim.wo[in_win].wrap = true
  vim.wo[in_win].linebreak = true
  vim.wo[in_win].winfixwidth = true
  vim.wo[in_win].winfixheight = true
  if vim.fn.exists("+winfixbuf") == 1 then
    vim.wo[in_win].winfixbuf = true
  end
  vim.wo[in_win].number = false
  vim.wo[in_win].relativenumber = false
  vim.wo[in_win].signcolumn = "no"
  vim.wo[in_win].foldcolumn = "0"
  vim.wo[in_win].cursorline = false

  -- Re-ensure panel width after inner split
  pcall(vim.api.nvim_win_set_width, out_win, width)

  self.output_buf = out_buf
  self.output_win = out_win
  self.input_buf = in_buf
  self.input_win = in_win
end

function UI:_setup_keymaps()
  local out_buf = self.output_buf
  local in_buf = self.input_buf
  if not out_buf or not in_buf then
    return
  end

  local cb = self._callbacks

  -- Option A (Asymmetric Safe):
  -- NEVER map <Esc> anywhere!

  -- Output pane (read-only): single-key `q` closes panel & ends session
  vim.keymap.set("n", "q", function()
    if cb.on_close then
      cb.on_close()
    end
  end, { buffer = out_buf, silent = true, desc = "InstantMate: Close panel and end session" })

  -- Output pane: <Tab> switches to Input pane
  vim.keymap.set("n", "<Tab>", function()
    self:focus_input(false)
  end, { buffer = out_buf, silent = true, desc = "InstantMate: Switch to input pane" })

  -- Output pane: i / a jump to Input pane and enter Insert mode
  vim.keymap.set("n", "i", function()
    self:focus_input(true)
  end, { buffer = out_buf, silent = true, desc = "InstantMate: Jump to input pane (Insert)" })

  vim.keymap.set("n", "a", function()
    self:focus_input(true)
  end, { buffer = out_buf, silent = true, desc = "InstantMate: Jump to input pane (Insert)" })

  -- Output pane: gy yanks markdown code block under cursor
  vim.keymap.set("n", "gy", function()
    self:yank_code_block()
  end, { buffer = out_buf, silent = true, desc = "InstantMate: Yank code block under cursor" })

  -- Output pane: gf / gF / <CR> jump to file:line reference in editor window
  vim.keymap.set("n", "gf", function()
    self:jump_to_file_under_cursor()
  end, { buffer = out_buf, silent = true, desc = "InstantMate: Jump to file:line in editor" })

  vim.keymap.set("n", "gF", function()
    self:jump_to_file_under_cursor()
  end, { buffer = out_buf, silent = true, desc = "InstantMate: Jump to file:line in editor" })

  vim.keymap.set("n", "<CR>", function()
    self:jump_to_file_under_cursor()
  end, { buffer = out_buf, silent = true, desc = "InstantMate: Jump to file:line in editor" })

  -- Both panes (Normal): gm opens Model & Effort selector popup
  local function bind_select_model(buf)
    vim.keymap.set("n", "gm", function()
      if cb.on_select_model then
        cb.on_select_model()
      end
    end, { buffer = buf, silent = true, desc = "InstantMate: Select model and effort" })
  end
  bind_select_model(out_buf)
  bind_select_model(in_buf)

  -- Both panes (Normal): go opens full rendered Markdown + Mermaid preview in browser
  local function bind_open_preview(buf)
    vim.keymap.set("n", "go", function()
      self:open_preview()
    end, { buffer = buf, silent = true, desc = "InstantMate: Open response preview in browser" })
  end
  bind_open_preview(out_buf)
  bind_open_preview(in_buf)

  -- Input pane: Insert <CR> sends prompt; <S-CR> / <C-j> insert newline
  vim.keymap.set("i", "<CR>", function()
    self:submit_input()
  end, { buffer = in_buf, silent = true, desc = "InstantMate: Send prompt" })

  vim.keymap.set("i", "<S-CR>", "<CR>", {
    buffer = in_buf,
    noremap = true,
    silent = true,
    desc = "InstantMate: Insert newline",
  })

  vim.keymap.set("i", "<C-j>", "<CR>", {
    buffer = in_buf,
    noremap = true,
    silent = true,
    desc = "InstantMate: Insert newline",
  })

  -- Input pane: Normal <Tab> switches to Output pane (NO `q` mapping in Input pane!)
  vim.keymap.set("n", "<Tab>", function()
    self:focus_output()
  end, { buffer = in_buf, silent = true, desc = "InstantMate: Switch to output pane" })

  -- Both panes: <C-c> cancels ONLY while streaming; native pass-through when idle
  local function bind_ctrl_c(buf)
    vim.keymap.set({ "n", "i", "x" }, "<C-c>", function()
      if cb.is_streaming and cb.is_streaming() then
        vim.schedule(function()
          if cb.on_cancel then
            cb.on_cancel()
          end
        end)
        return ""
      end
      return "\3"
    end, {
      buffer = buf,
      expr = true,
      noremap = true,
      silent = true,
      desc = "InstantMate: Cancel streaming (pass-through when idle)",
    })
  end

  bind_ctrl_c(out_buf)
  bind_ctrl_c(in_buf)
end

function UI:_setup_autocmds()
  local group = vim.api.nvim_create_augroup("InstantMateUI_" .. tostring(self.id), { clear = true })
  self._augroup = group

  -- Auto-resize input pane height as user types (between input_height and max_input_height)
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = group,
    buffer = self.input_buf,
    callback = function()
      self:resize_input()
    end,
  })

  -- Closing either pane via :q / <C-w>q / <C-w>c immediately closes sibling & ends session
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      if self._closing then
        return
      end
      local closed_win = tonumber(ev.match)
      if closed_win and (closed_win == self.output_win or closed_win == self.input_win) then
        if self._callbacks.on_close then
          self._callbacks.on_close(closed_win)
        else
          self:close(closed_win)
        end
      end
    end,
  })

  -- Preserve right 1/3 width on terminal resize
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      if self._closing then
        return
      end
      self:preserve_width()
    end,
  })

  -- Self-healing guard: if any external plugin forces a foreign buffer into output_win or input_win
  -- (e.g. via nvim_win_set_buf bypassing winfixbuf), immediately restore our scratch buffer and
  -- redirect the foreign buffer to the left editor window.
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function()
      if self._closing or self._restoring_buf then
        return
      end
      local cur_win = vim.api.nvim_get_current_win()
      local expected_buf = nil
      if cur_win == self.output_win then
        expected_buf = self.output_buf
      elseif cur_win == self.input_win then
        expected_buf = self.input_buf
      else
        return
      end

      local foreign_buf = vim.api.nvim_win_get_buf(cur_win)
      if not expected_buf or foreign_buf == expected_buf or not vim.api.nvim_buf_is_valid(expected_buf) then
        return
      end

      self._restoring_buf = true
      pcall(function()
        local has_wfb = vim.fn.exists("+winfixbuf") == 1
        if has_wfb then
          vim.wo[cur_win].winfixbuf = false
        end
        vim.api.nvim_win_set_buf(cur_win, expected_buf)
        if has_wfb then
          vim.wo[cur_win].winfixbuf = true
        end

        if vim.api.nvim_buf_is_valid(foreign_buf) then
          local target_win = self:_find_or_create_editor_win()
          vim.api.nvim_set_current_win(target_win)
          vim.api.nvim_win_set_buf(target_win, foreign_buf)
          self.origin_win = target_win
        end
      end)
      self._restoring_buf = false
    end,
  })
end

function UI:is_open()
  if self._closing then
    return false
  end
  local out_valid = self.output_win ~= nil and vim.api.nvim_win_is_valid(self.output_win)
  local in_valid = self.input_win ~= nil and vim.api.nvim_win_is_valid(self.input_win)
  return out_valid or in_valid
end

---@param winid? integer
---@return boolean
function UI:is_panel_win(winid)
  winid = winid or vim.api.nvim_get_current_win()
  return winid == self.output_win or winid == self.input_win
end

function UI:preserve_width()
  local width = M.calc_width(self.cfg.ui)
  if self.output_win and vim.api.nvim_win_is_valid(self.output_win) then
    pcall(vim.api.nvim_win_set_width, self.output_win, width)
  elseif self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
    pcall(vim.api.nvim_win_set_width, self.input_win, width)
  end
  self:update_winbars()
end

function UI:resize_input()
  if not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
    return
  end
  if not self.input_win or not vim.api.nvim_win_is_valid(self.input_win) then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(self.input_buf)
  local ui_cfg = self.cfg.ui
  local desired = math.max(ui_cfg.input_height, math.min(ui_cfg.max_input_height, line_count))
  if vim.api.nvim_win_get_height(self.input_win) ~= desired then
    pcall(vim.api.nvim_win_set_height, self.input_win, desired)
  end
end

---@param label string
function UI:set_agent_label(label)
  self.agent_label = label or "agent"
  self:update_winbars()
end

---@param label string
function UI:set_context_label(label)
  self.context_label = label or ""
  self:update_winbars()
end

---@param status_text? string
function UI:set_status(status_text)
  self.status_text = status_text or ""
  self:update_winbars()
end

function UI:update_winbars()
  if self.output_win and vim.api.nvim_win_is_valid(self.output_win) then
    local status = ""
    if self._spinner_timer then
      local frame = SPINNER_FRAMES[self._spinner_idx] or SPINNER_FRAMES[1]
      status = self.status_text ~= "" and (frame .. " " .. self.status_text) or frame
    elseif self.status_text ~= "" then
      status = self.status_text
    end
    local out_width = vim.api.nvim_win_get_width(self.output_win)
    local bar = M.format_output_winbar(out_width, self.agent_label, self.context_label, status)
    pcall(function()
      vim.wo[self.output_win].winbar = bar
    end)
  end

  if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
    local in_width = vim.api.nvim_win_get_width(self.input_win)
    local close_key = self.cfg.keymaps and self.cfg.keymaps.close
    local bar = M.format_input_winbar(in_width, close_key)
    pcall(function()
      vim.wo[self.input_win].winbar = bar
    end)
  end
end

---@param status_text? string
function UI:start_spinner(status_text)
  if status_text ~= nil then
    self.status_text = status_text
  end
  if self._spinner_timer then
    self:update_winbars()
    return
  end

  self._spinner_idx = 1
  local timer = uv.new_timer()
  self._spinner_timer = timer
  self:update_winbars()

  if timer then
    timer:start(100, 100, function()
      if self._closing or self._spinner_timer ~= timer then
        return
      end
      self._spinner_idx = (self._spinner_idx % #SPINNER_FRAMES) + 1
      vim.schedule(function()
        if not self._closing then
          self:update_winbars()
        end
      end)
    end)
  end
end

function UI:stop_spinner()
  self.status_text = ""
  if self._spinner_timer then
    local timer = self._spinner_timer
    self._spinner_timer = nil
    pcall(function()
      timer:stop()
    end)
    if not timer:is_closing() then
      pcall(function()
        timer:close()
      end)
    end
  end
  self:update_winbars()
end

---@param enter_insert? boolean
function UI:focus_input(enter_insert)
  if not self.input_win or not vim.api.nvim_win_is_valid(self.input_win) then
    return
  end
  vim.api.nvim_set_current_win(self.input_win)
  if enter_insert then
    vim.cmd("startinsert")
  end
end

---@param enabled boolean
function UI:set_output_line_numbers(enabled)
  if not self.output_win or not vim.api.nvim_win_is_valid(self.output_win) then
    return
  end
  if enabled then
    local use_rnu = (vim.go.relativenumber == true)
    if not use_rnu and self.origin_win and vim.api.nvim_win_is_valid(self.origin_win) then
      use_rnu = (vim.wo[self.origin_win].relativenumber == true)
    end
    vim.wo[self.output_win].number = true
    vim.wo[self.output_win].relativenumber = use_rnu
  else
    vim.wo[self.output_win].number = false
    vim.wo[self.output_win].relativenumber = false
  end
end

---@return boolean enabled
function UI:toggle_line_numbers()
  local cur = false
  if self.output_win and vim.api.nvim_win_is_valid(self.output_win) then
    cur = (vim.wo[self.output_win].number == true) or (vim.wo[self.output_win].relativenumber == true)
  end
  local next_state = not cur
  self:set_output_line_numbers(next_state)
  return next_state
end

function UI:focus_output()
  if not self.output_win or not vim.api.nvim_win_is_valid(self.output_win) then
    return
  end
  vim.api.nvim_set_current_win(self.output_win)
  if vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
    vim.cmd("stopinsert")
  end
end

function UI:focus_origin()
  if self.origin_win and vim.api.nvim_win_is_valid(self.origin_win) then
    vim.api.nvim_set_current_win(self.origin_win)
    if vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
      vim.cmd("stopinsert")
    end
  end
end

---@return string
function UI:get_input_text()
  if not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
    return ""
  end
  local lines = vim.api.nvim_buf_get_lines(self.input_buf, 0, -1, false)
  return table.concat(lines, "\n")
end

function UI:clear_input()
  if not self.input_buf or not vim.api.nvim_buf_is_valid(self.input_buf) then
    return
  end
  vim.api.nvim_buf_set_lines(self.input_buf, 0, -1, false, { "" })
  self:resize_input()
end

function UI:submit_input()
  local cb = self._callbacks
  if cb.is_streaming and cb.is_streaming() then
    vim.notify("instant-mate: response in progress (press <C-c> to cancel)", vim.log.levels.INFO)
    return
  end
  local raw = self:get_input_text()
  local trimmed = vim.trim(raw)
  if trimmed == "" then
    return
  end
  self:clear_input()
  if cb.on_submit then
    cb.on_submit(trimmed)
  end
end

---@param fn fun(buf: integer)
function UI:_with_output_buf(fn)
  local buf = self.output_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  vim.bo[buf].modifiable = true
  local ok, err = pcall(fn, buf)
  vim.bo[buf].modifiable = false

  if not ok then
    error(err)
  end
end

---@param line integer 1-based line number
function UI:scroll_output_to_top(line)
  local win = self.output_win
  local buf = self.output_buf
  if not win or not vim.api.nvim_win_is_valid(win) or not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local max_line = math.max(1, vim.api.nvim_buf_line_count(buf))
  local target = math.max(1, math.min(line, max_line))
  vim.api.nvim_win_call(win, function()
    pcall(vim.fn.winrestview, {
      lnum = target,
      col = 0,
      topline = target,
      leftcol = 0,
    })
  end)
end

---@param buf integer
---@return boolean
local function is_empty_buf(buf)
  local count = vim.api.nvim_buf_line_count(buf)
  if count == 0 then
    return true
  end
  if count == 1 then
    local first = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    return first == ""
  end
  return false
end

---@param new_lines string[]
---@return integer start_line 1-based line number where new_lines begins
function UI:_append_block_lines(new_lines)
  local start_line = 1
  self:_with_output_buf(function(buf)
    if is_empty_buf(buf) then
      start_line = 1
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, new_lines)
    else
      local prev_count = vim.api.nvim_buf_line_count(buf)
      local last_line = vim.api.nvim_buf_get_lines(buf, -2, -1, false)[1]
      local prefix = (last_line ~= "") and { "" } or {}
      start_line = prev_count + #prefix + 1
      local combined = vim.list_extend(prefix, new_lines)
      vim.api.nvim_buf_set_lines(buf, -1, -1, false, combined)
    end
  end)
  return start_line
end

---@param text string
---@param context_label? string
function UI:append_user_turn(text, context_label)
  local lines = { "## You" }
  if context_label and context_label ~= "" then
    table.insert(lines, string.format("> Context: `%s`", context_label))
    table.insert(lines, "")
  end
  for _, l in ipairs(vim.split(text, "\n", { plain = true })) do
    table.insert(lines, l)
  end
  local start_line = self:_append_block_lines(lines)
  self._last_block = "user"
  self:scroll_output_to_top(start_line)
end

---@param display_name string
function UI:begin_assistant_turn(display_name)
  self:_append_block_lines({ "## " .. display_name, "" })
  self._last_block = "assistant_header"
end

---@param delta string
function UI:append_text(delta)
  if not delta or delta == "" then
    return
  end

  self:_with_output_buf(function(buf)
    if self._last_block == "tool" or self._last_block == "notice" or self._last_block == "error" then
      vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "", "" })
    end

    local parts = vim.split(delta, "\n", { plain = true })
    local line_count = vim.api.nvim_buf_line_count(buf)
    local last_line = vim.api.nvim_buf_get_lines(buf, line_count - 1, line_count, false)[1] or ""

    parts[1] = last_line .. parts[1]
    vim.api.nvim_buf_set_lines(buf, line_count - 1, line_count, false, parts)
  end)

  self._last_block = "assistant_text"
end

---@param ev InstantMateToolEvent
function UI:append_tool_event(ev)
  if not self.cfg.ui.show_tool_events then
    return
  end
  if ev.status ~= "running" then
    return
  end
  local detail = (ev.detail and ev.detail ~= "") and (" " .. ev.detail) or ""
  local line = string.format("> ⚙ %s%s", ev.name or "tool", detail)

  self:_with_output_buf(function(buf)
    local line_count = vim.api.nvim_buf_line_count(buf)
    local last_line = vim.api.nvim_buf_get_lines(buf, line_count - 1, line_count, false)[1] or ""
    if last_line == "" then
      vim.api.nvim_buf_set_lines(buf, line_count - 1, line_count, false, { line })
    else
      vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "", line })
    end
  end)

  self._last_block = "tool"
end

---@param msg string
function UI:append_error(msg)
  local lines = {}
  for i, l in ipairs(vim.split(tostring(msg), "\n", { plain = true })) do
    if i == 1 then
      table.insert(lines, "> ⚠ Error: " .. l)
    else
      table.insert(lines, "> " .. l)
    end
  end
  self:_append_block_lines(lines)
  self._last_block = "error"
end

---@param msg string
function UI:append_notice(msg)
  self:_append_block_lines({ "> ℹ " .. tostring(msg) })
  self._last_block = "notice"
end

---@param winid? integer
---@return boolean
local function is_winfixbuf(winid)
  if not winid or not vim.api.nvim_win_is_valid(winid) then
    return false
  end
  if vim.fn.exists("+winfixbuf") ~= 1 then
    return false
  end
  return vim.wo[winid].winfixbuf == true
end

---@return integer
function UI:_find_or_create_editor_win()
  if
    self.origin_win
    and vim.api.nvim_win_is_valid(self.origin_win)
    and not self:is_panel_win(self.origin_win)
    and not is_winfixbuf(self.origin_win)
  then
    return self.origin_win
  end

  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if not self:is_panel_win(w) and not is_winfixbuf(w) then
      local wcfg = vim.api.nvim_win_get_config(w)
      if not wcfg or not wcfg.relative or wcfg.relative == "" then
        return w
      end
    end
  end

  vim.cmd("topleft vsplit")
  return vim.api.nvim_get_current_win()
end

---@return boolean
function UI:jump_to_file_under_cursor()
  if not self.output_buf or not vim.api.nvim_buf_is_valid(self.output_buf) then
    return false
  end
  if not self.output_win or not vim.api.nvim_win_is_valid(self.output_win) then
    return false
  end

  local cur = vim.api.nvim_win_get_cursor(self.output_win)
  local line = vim.api.nvim_buf_get_lines(self.output_buf, cur[1] - 1, cur[1], false)[1] or ""
  local cwd = (self._callbacks.get_cwd and self._callbacks.get_cwd()) or vim.fn.getcwd()
  local loc = M.extract_file_location(line, cur[2], cwd)
  if not loc then
    vim.notify("instant-mate: no file reference found on this line", vim.log.levels.INFO)
    return false
  end

  local target_win = self:_find_or_create_editor_win()
  vim.api.nvim_set_current_win(target_win)

  local cur_buf_path = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(target_win))
  local cur_real = (cur_buf_path ~= "") and (uv.fs_realpath(cur_buf_path) or vim.fs.normalize(cur_buf_path)) or ""
  if cur_real ~= loc.path then
    vim.cmd("edit " .. vim.fn.fnameescape(loc.path))
  end

  local buf = vim.api.nvim_win_get_buf(target_win)
  local max_line = math.max(1, vim.api.nvim_buf_line_count(buf))
  local target_line = loc.line and math.max(1, math.min(loc.line, max_line)) or nil
  if target_line then
    local target_col = math.max(0, (loc.col or 1) - 1)
    pcall(vim.api.nvim_win_set_cursor, target_win, { target_line, target_col })
    pcall(vim.cmd, "normal! zz")
  end

  self.origin_win = target_win
  return true
end

function UI:yank_code_block()
  if not self.output_buf or not vim.api.nvim_buf_is_valid(self.output_buf) then
    return nil
  end
  if not self.output_win or not vim.api.nvim_win_is_valid(self.output_win) then
    return nil
  end

  local cursor_line = vim.api.nvim_win_get_cursor(self.output_win)[1]
  local lines = vim.api.nvim_buf_get_lines(self.output_buf, 0, -1, false)
  local code = M.extract_code_block(lines, cursor_line)
  if not code then
    vim.notify("instant-mate: cursor is not inside a markdown code block", vim.log.levels.WARN)
    return nil
  end

  pcall(vim.fn.setreg, "+", code)
  pcall(vim.fn.setreg, '"', code)
  vim.notify("instant-mate: yanked code block to clipboard", vim.log.levels.INFO)
  return code
end

---@param opts? { opener?: fun(path: string): any, string? }
---@return boolean ok, string? path_or_err
function UI:open_preview(opts)
  if not self.output_buf or not vim.api.nvim_buf_is_valid(self.output_buf) then
    vim.notify("instant-mate: no response buffer available", vim.log.levels.WARN)
    return false, "no response buffer available"
  end

  local lines = vim.api.nvim_buf_get_lines(self.output_buf, 0, -1, false)
  local markdown = table.concat(lines, "\n")
  if vim.trim(markdown) == "" then
    vim.notify("instant-mate: no response to preview yet", vim.log.levels.INFO)
    return false, "no response to preview yet"
  end

  local cursor_line = 1
  if self.output_win and vim.api.nvim_win_is_valid(self.output_win) then
    cursor_line = vim.api.nvim_win_get_cursor(self.output_win)[1]
  end
  local active_turn = preview.find_turn_index(lines, cursor_line)

  local ok, res = preview.open({
    markdown = markdown,
    agent_label = self.agent_label,
    context_label = self.context_label,
    active_turn = active_turn,
    opener = opts and opts.opener or nil,
  })
  if not ok then
    vim.notify("instant-mate: failed to open preview: " .. tostring(res), vim.log.levels.ERROR)
    return false, res
  end

  vim.notify("instant-mate: opened response preview in browser", vim.log.levels.INFO)
  return true, res
end

---@param already_closed_win? integer
function UI:close(already_closed_win)
  if self._closing then
    return
  end
  self._closing = true

  self:stop_spinner()

  if self._augroup then
    pcall(vim.api.nvim_del_augroup_by_id, self._augroup)
    self._augroup = nil
  end

  local wins = { self.input_win, self.output_win }
  self.input_win = nil
  self.output_win = nil

  for _, win in ipairs(wins) do
    if win and win ~= already_closed_win and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end

  local bufs = { self.input_buf, self.output_buf }
  self.input_buf = nil
  self.output_buf = nil

  for _, buf in ipairs(bufs) do
    if buf and vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end

  self:focus_origin()
end

return M
