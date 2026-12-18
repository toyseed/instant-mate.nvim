local M = {}

local NS = vim.api.nvim_create_namespace("instant_mate_picker")

---@class InstantMateModelItem
---@field kind? "default"|"model"|"custom"
---@field id? string
---@field label string
---@field efforts? string[]
---@field variants? table<string, string>

---@class InstantMatePickerAgentEntry
---@field name string
---@field display_name string
---@field adapter InstantMateAdapter
---@field agent_config InstantMateAgentConfig
---@field current_model? string
---@field current_effort? string

---@class InstantMatePickerHandle
---@field win integer
---@field buf integer
---@field close fun(self: InstantMatePickerHandle)
---@field get_state fun(self: InstantMatePickerHandle): table

---@type InstantMatePickerHandle?
local active_picker = nil

---@param list string[]
---@param target? string
---@return integer?
local function index_of(list, target)
  if not target then
    return nil
  end
  for i, v in ipairs(list) do
    if v == target then
      return i
    end
  end
  return nil
end

---@param item InstantMateModelItem
---@param current_model? string
---@return boolean, string? matched_effort
function M.matches_current(item, current_model)
  if item.kind == "default" then
    return (current_model == nil or current_model == ""), nil
  end
  if not current_model or current_model == "" then
    return false, nil
  end
  if item.variants then
    for eff, variant_id in pairs(item.variants) do
      if variant_id == current_model then
        return true, eff
      end
    end
  end
  if item.id == current_model then
    return true, nil
  end
  return false, nil
end

---@param item InstantMateModelItem
---@param effort? string
---@return { model?: string, effort?: string }
function M.resolve_choice(item, effort)
  local clean_eff = (effort and effort ~= "" and effort ~= "default") and effort or nil

  if item.kind == "default" then
    return {
      model = nil,
      effort = clean_eff,
    }
  end

  if item.variants and clean_eff and item.variants[clean_eff] then
    return {
      model = item.variants[clean_eff],
      effort = clean_eff,
    }
  end

  return {
    model = item.id,
    effort = clean_eff,
  }
end

---@param raw_models InstantMateModelItem[]
---@param default_efforts string[]
---@param current_model? string
---@return InstantMateModelItem[]
function M.build_items(raw_models, default_efforts, current_model)
  local items = {
    {
      kind = "default",
      id = nil,
      label = "Default (CLI)",
      efforts = vim.deepcopy(default_efforts),
      variants = {},
    },
  }

  local found_current = (current_model == nil or current_model == "")
  for _, m in ipairs(raw_models or {}) do
    local entry = {
      kind = "model",
      id = m.id,
      label = m.label or m.id or "",
      efforts = m.efforts and vim.deepcopy(m.efforts) or {},
      variants = m.variants and vim.deepcopy(m.variants) or {},
    }
    if not found_current then
      local matched = M.matches_current(entry, current_model)
      if matched then
        found_current = true
      end
    end
    table.insert(items, entry)
  end

  if not found_current and type(current_model) == "string" and current_model ~= "" then
    table.insert(items, {
      kind = "model",
      id = current_model,
      label = current_model .. " (custom)",
      efforts = vim.deepcopy(default_efforts),
      variants = {},
    })
  end

  table.insert(items, {
    kind = "custom",
    id = "__custom__",
    label = "+ Custom model...",
    efforts = vim.deepcopy(default_efforts),
    variants = {},
  })

  return items
end

---@param opts {
---  agents?: InstantMatePickerAgentEntry[],
---  initial_agent?: string,
---  agent_name?: string,
---  agent_display?: string,
---  agent_config?: InstantMateAgentConfig,
---  adapter?: InstantMateAdapter,
---  current_model?: string,
---  current_effort?: string,
---  cwd?: string,
---  on_confirm: fun(choice: { agent: string, model?: string, effort?: string }),
---  on_cancel?: fun(),
---}
---@return InstantMatePickerHandle
function M.open(opts)
  if active_picker then
    pcall(function()
      active_picker:close()
    end)
    active_picker = nil
  end

  local prev_win = vim.api.nvim_get_current_win()

  ---@type InstantMatePickerAgentEntry[]
  local agent_entries = opts.agents
  if type(agent_entries) ~= "table" or #agent_entries == 0 then
    agent_entries = {
      {
        name = opts.agent_name or (opts.adapter and opts.adapter.name) or "agent",
        display_name = opts.agent_display or (opts.adapter and opts.adapter.display_name) or opts.agent_name or "Agent",
        adapter = opts.adapter,
        agent_config = opts.agent_config or {},
        current_model = opts.current_model,
        current_effort = opts.current_effort,
      },
    }
  end

  local initial_agent_idx = 1
  local target_initial = opts.initial_agent or opts.agent_name
  if target_initial then
    for i, entry in ipairs(agent_entries) do
      if entry.name == target_initial then
        initial_agent_idx = i
        break
      end
    end
  end

  local state = {
    agents = agent_entries,
    agent_idx = initial_agent_idx,
    items = {},
    selected_idx = 1,
    selected_effort = "default",
    loading = false,
    load_error = nil,
    load_seq = 0,
    closed = false,
  }

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  vim.bo[buf].filetype = "instant-mate-picker"
  vim.bo[buf].modifiable = false

  local win = nil
  local augroup = nil

  ---@return InstantMatePickerAgentEntry
  local function active_agent()
    return state.agents[state.agent_idx] or state.agents[1]
  end

  local function active_default_efforts()
    local ag = active_agent()
    return (ag.adapter and ag.adapter.default_efforts) or { "default", "low", "medium", "high" }
  end

  local function current_item()
    return state.items[state.selected_idx] or state.items[1]
  end

  local function current_efforts()
    local item = current_item()
    if item and type(item.efforts) == "table" and #item.efforts > 0 then
      return item.efforts
    end
    return {}
  end

  local function sync_effort_for_item(preferred_effort)
    local effs = current_efforts()
    if #effs == 0 then
      state.selected_effort = nil
      return
    end
    local target = preferred_effort or state.selected_effort
    if target and index_of(effs, target) then
      state.selected_effort = target
      return
    end
    if index_of(effs, "medium") then
      state.selected_effort = "medium"
    elseif index_of(effs, "default") then
      state.selected_effort = "default"
    else
      state.selected_effort = effs[1]
    end
  end

  local function apply_initial_selection()
    local ag = active_agent()
    for i, item in ipairs(state.items) do
      local matched, matched_eff = M.matches_current(item, ag.current_model)
      if matched then
        state.selected_idx = i
        sync_effort_for_item(matched_eff or ag.current_effort)
        return
      end
    end
    state.selected_idx = 1
    sync_effort_for_item(ag.current_effort)
  end

  state.items = M.build_items({}, active_default_efforts(), active_agent().current_model)
  apply_initial_selection()

  local function calc_geometry(lines)
    local max_w = 60
    for _, l in ipairs(lines) do
      local w = vim.fn.strdisplaywidth(l)
      if w + 2 > max_w then
        max_w = w + 2
      end
    end
    local width = math.min(max_w, math.max(38, vim.o.columns - 6))
    local height = math.min(#lines, math.max(10, vim.o.lines - 6))
    local row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1)
    local col = math.max(0, math.floor((vim.o.columns - width) / 2))
    return width, height, row, col
  end

  local function render()
    if state.closed or not vim.api.nvim_buf_is_valid(buf) then
      return
    end

    local ag = active_agent()
    local lines = {}
    local highlights = {}
    local sep_w = 58
    local sep = " " .. string.rep("─", sep_w)

    -- Agent selector row
    local agent_parts = { "  Agent: " }
    local ag_byte_pos = #"  Agent: "
    local ag_hl_range = nil
    for i, entry in ipairs(state.agents) do
      local label = entry.display_name or entry.name
      local token
      if i == state.agent_idx then
        token = "[" .. label .. "]"
        ag_hl_range = { start_col = ag_byte_pos + 1, end_col = ag_byte_pos + 1 + #token }
      else
        token = " " .. label .. " "
      end
      table.insert(agent_parts, token)
      ag_byte_pos = ag_byte_pos + #token + 1
    end
    table.insert(lines, table.concat(agent_parts, " "))
    table.insert(highlights, { line = 0, col_start = 0, col_end = 9, hl = "Title" })
    if ag_hl_range then
      table.insert(highlights, {
        line = 0,
        col_start = ag_hl_range.start_col,
        col_end = ag_hl_range.end_col,
        hl = "Search",
      })
    end

    table.insert(lines, sep)
    table.insert(highlights, { line = #lines - 1, col_start = 0, col_end = -1, hl = "Comment" })

    -- Model section header
    local header = "  Model"
    if state.loading then
      header = header .. "  (loading...)"
    elseif state.load_error then
      header = header .. "  (offline fallback)"
    end
    table.insert(lines, header)
    table.insert(highlights, { line = #lines - 1, col_start = 0, col_end = -1, hl = "Title" })

    local model_start_line = #lines
    for i, item in ipairs(state.items) do
      local is_sel = (i == state.selected_idx)
      local is_cur = M.matches_current(item, ag.current_model)
      local cursor_mark = is_sel and "▸" or " "
      local cur_mark = is_cur and "●" or " "
      local suffix = ""
      if item.kind == "model" and item.efforts and #item.efforts > 0 then
        suffix = "  (" .. table.concat(item.efforts, "/") .. ")"
      end
      local line = string.format(" %s %s %-28s%s", cursor_mark, cur_mark, item.label, suffix)
      table.insert(lines, line)

      local lidx = #lines - 1
      if is_sel then
        table.insert(highlights, { line = lidx, col_start = 0, col_end = -1, hl = "CursorLine" })
      elseif item.kind == "custom" then
        table.insert(highlights, { line = lidx, col_start = 0, col_end = -1, hl = "Special" })
      end
      if suffix ~= "" then
        local s_start = #line - #suffix
        table.insert(highlights, { line = lidx, col_start = s_start, col_end = #line, hl = "Comment" })
      end
    end

    table.insert(lines, sep)
    table.insert(highlights, { line = #lines - 1, col_start = 0, col_end = -1, hl = "Comment" })

    -- Effort row
    local effs = current_efforts()
    local eff_line
    local eff_hl_range = nil
    if #effs == 0 then
      eff_line = "  Effort:  (fixed by model)"
    else
      local parts = { "  Effort: " }
      local byte_pos = #"  Effort: "
      for _, eff in ipairs(effs) do
        local token
        if eff == state.selected_effort then
          token = "[" .. eff .. "]"
          eff_hl_range = { start_col = byte_pos + 1, end_col = byte_pos + 1 + #token }
        else
          token = " " .. eff .. " "
        end
        table.insert(parts, token)
        byte_pos = byte_pos + #token + 1
      end
      eff_line = table.concat(parts, " ")
    end
    table.insert(lines, eff_line)
    local eff_lidx = #lines - 1
    table.insert(highlights, { line = eff_lidx, col_start = 0, col_end = 10, hl = "Title" })
    if eff_hl_range then
      table.insert(highlights, {
        line = eff_lidx,
        col_start = eff_hl_range.start_col,
        col_end = eff_hl_range.end_col,
        hl = "Search",
      })
    elseif #effs == 0 then
      table.insert(highlights, { line = eff_lidx, col_start = 10, col_end = -1, hl = "Comment" })
    end

    table.insert(lines, sep)
    table.insert(highlights, { line = #lines - 1, col_start = 0, col_end = -1, hl = "Comment" })

    local footer = (#state.agents > 1)
        and "  H/L:agent  j/k:model  h/l:effort  CR:apply  r:refresh  q/Esc:close"
      or "  j/k:model  h/l:effort  CR:apply  r:refresh  q/Esc:close"
    table.insert(lines, footer)
    table.insert(highlights, { line = #lines - 1, col_start = 0, col_end = -1, hl = "Comment" })

    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false

    vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    for _, h in ipairs(highlights) do
      pcall(vim.api.nvim_buf_add_highlight, buf, NS, h.hl, h.line, h.col_start, h.col_end)
    end

    local width, height, row, col = calc_geometry(lines)
    local title = " instant-mate: Agent / Model / Effort "
    if not win or not vim.api.nvim_win_is_valid(win) then
      win = vim.api.nvim_open_win(buf, true, {
        relative = "editor",
        width = width,
        height = height,
        row = row,
        col = col,
        style = "minimal",
        border = "rounded",
        title = title,
        title_pos = "center",
        zindex = 60,
      })
      vim.wo[win].cursorline = false
      vim.wo[win].wrap = false
      vim.cmd("stopinsert")
    else
      pcall(vim.api.nvim_win_set_config, win, {
        relative = "editor",
        width = width,
        height = height,
        row = row,
        col = col,
        title = title,
        title_pos = "center",
      })
    end

    local target_line = math.min(#lines, model_start_line + state.selected_idx)
    pcall(vim.api.nvim_win_set_cursor, win, { target_line, 0 })
  end

  local function close_picker(restore_focus)
    if state.closed then
      return
    end
    state.closed = true
    if augroup then
      pcall(vim.api.nvim_del_augroup_by_id, augroup)
      augroup = nil
    end
    if win and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
    win = nil
    if active_picker and active_picker.buf == buf then
      active_picker = nil
    end
    if restore_focus and prev_win and vim.api.nvim_win_is_valid(prev_win) then
      pcall(vim.api.nvim_set_current_win, prev_win)
    end
  end

  local function load_models(force_refresh)
    local ag = active_agent()
    local adapter = ag.adapter
    state.load_seq = state.load_seq + 1
    local my_seq = state.load_seq

    state.items = M.build_items({}, active_default_efforts(), ag.current_model)
    apply_initial_selection()

    if not adapter or type(adapter.list_models) ~= "function" then
      state.loading = false
      state.load_error = nil
      render()
      return
    end

    state.loading = true
    state.load_error = nil
    render()

    adapter.list_models(ag.agent_config, function(fetched, err)
      if state.closed or state.load_seq ~= my_seq then
        return
      end
      state.loading = false
      state.load_error = err
      state.items = M.build_items(fetched or {}, active_default_efforts(), ag.current_model)
      apply_initial_selection()
      render()
    end, {
      force_refresh = force_refresh,
      cwd = opts.cwd,
    })
  end

  local function cycle_agent(delta)
    local n = #state.agents
    if n <= 1 then
      return
    end
    state.agent_idx = ((state.agent_idx - 1 + delta) % n) + 1
    load_models(false)
  end

  local function move_model(delta)
    local n = #state.items
    if n == 0 then
      return
    end
    state.selected_idx = ((state.selected_idx - 1 + delta) % n) + 1
    sync_effort_for_item()
    render()
  end

  local function cycle_effort(delta)
    local effs = current_efforts()
    if #effs == 0 then
      return
    end
    local idx = index_of(effs, state.selected_effort) or 1
    local next_idx = ((idx - 1 + delta) % #effs) + 1
    state.selected_effort = effs[next_idx]
    render()
  end

  local function confirm()
    local ag = active_agent()
    local item = current_item()
    local eff = state.selected_effort
    if not item then
      close_picker(true)
      return
    end

    if item.kind == "custom" then
      close_picker(true)
      vim.ui.input({
        prompt = string.format("Custom %s model ID: ", ag.name),
        default = ag.current_model or "",
      }, function(input)
        if not input then
          if opts.on_cancel then
            opts.on_cancel()
          end
          return
        end
        local trimmed = vim.trim(input)
        if trimmed == "" then
          if opts.on_cancel then
            opts.on_cancel()
          end
          return
        end
        local clean_eff = (eff and eff ~= "" and eff ~= "default") and eff or nil
        opts.on_confirm({ agent = ag.name, model = trimmed, effort = clean_eff })
      end)
      return
    end

    local resolved = M.resolve_choice(item, eff)
    close_picker(true)
    opts.on_confirm({
      agent = ag.name,
      model = resolved.model,
      effort = resolved.effort,
    })
  end

  local function cancel()
    close_picker(true)
    if opts.on_cancel then
      opts.on_cancel()
    end
  end

  render()

  local map_opts = { buffer = buf, silent = true, nowait = true }
  vim.keymap.set("n", "H", function()
    cycle_agent(-1)
  end, map_opts)
  vim.keymap.set("n", "[", function()
    cycle_agent(-1)
  end, map_opts)
  vim.keymap.set("n", "L", function()
    cycle_agent(1)
  end, map_opts)
  vim.keymap.set("n", "]", function()
    cycle_agent(1)
  end, map_opts)
  vim.keymap.set("n", "j", function()
    move_model(1)
  end, map_opts)
  vim.keymap.set("n", "<Down>", function()
    move_model(1)
  end, map_opts)
  vim.keymap.set("n", "k", function()
    move_model(-1)
  end, map_opts)
  vim.keymap.set("n", "<Up>", function()
    move_model(-1)
  end, map_opts)
  vim.keymap.set("n", "l", function()
    cycle_effort(1)
  end, map_opts)
  vim.keymap.set("n", "<Right>", function()
    cycle_effort(1)
  end, map_opts)
  vim.keymap.set("n", "<Tab>", function()
    cycle_effort(1)
  end, map_opts)
  vim.keymap.set("n", "h", function()
    cycle_effort(-1)
  end, map_opts)
  vim.keymap.set("n", "<Left>", function()
    cycle_effort(-1)
  end, map_opts)
  vim.keymap.set("n", "<S-Tab>", function()
    cycle_effort(-1)
  end, map_opts)
  vim.keymap.set("n", "<CR>", confirm, map_opts)
  vim.keymap.set("n", "r", function()
    load_models(true)
  end, map_opts)
  vim.keymap.set("n", "q", cancel, map_opts)
  vim.keymap.set("n", "<Esc>", cancel, map_opts)

  augroup = vim.api.nvim_create_augroup("InstantMatePicker_" .. tostring(buf), { clear = true })
  vim.api.nvim_create_autocmd({ "BufLeave", "WinClosed" }, {
    group = augroup,
    buffer = buf,
    once = true,
    callback = function()
      close_picker(false)
    end,
  })

  load_models(false)

  local handle = {
    win = win,
    buf = buf,
    close = function()
      close_picker(true)
    end,
    get_state = function()
      return state
    end,
  }
  active_picker = handle
  return handle
end

---@return InstantMatePickerHandle?
function M.get_active()
  return active_picker
end

return M
