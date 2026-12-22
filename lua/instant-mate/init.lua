local adapters = require("instant-mate.adapters")
local config = require("instant-mate.config")
local context_mod = require("instant-mate.context")
local picker = require("instant-mate.picker")
local session_mod = require("instant-mate.session")
local state_mod = require("instant-mate.state")

local M = {}

---@type InstantMateSession?
local active_session = nil

---@type { mode: string|string[], lhs: string }[]
local registered_keymaps = {}

local function exit_visual_mode()
  if context_mod.is_visual_mode() then
    local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
    vim.api.nvim_feedkeys(esc, "nx", false)
  end
end

local function clear_global_keymaps()
  for _, km in ipairs(registered_keymaps) do
    pcall(vim.keymap.del, km.mode, km.lhs)
  end
  registered_keymaps = {}
end

---@param cfg InstantMateConfig
local function apply_global_keymaps(cfg)
  clear_global_keymaps()
  local km = cfg.keymaps or {}

  if type(km.toggle) == "string" and km.toggle ~= "" then
    vim.keymap.set({ "n", "x" }, km.toggle, function()
      M.toggle()
    end, { silent = true, desc = "InstantMate: Open / smart toggle / attach Visual context" })
    table.insert(registered_keymaps, { mode = { "n", "x" }, lhs = km.toggle })
  end

  if type(km.select_agent) == "string" and km.select_agent ~= "" then
    vim.keymap.set({ "n", "x" }, km.select_agent, function()
      M.select_agent()
    end, { silent = true, desc = "InstantMate: Select coding agent" })
    table.insert(registered_keymaps, { mode = { "n", "x" }, lhs = km.select_agent })
  end

  if type(km.select_model) == "string" and km.select_model ~= "" then
    vim.keymap.set("n", km.select_model, function()
      M.select_model()
    end, { silent = true, desc = "InstantMate: Select model and effort" })
    table.insert(registered_keymaps, { mode = "n", lhs = km.select_model })
  end

  if type(km.close) == "string" and km.close ~= "" then
    vim.keymap.set("n", km.close, function()
      M.close()
    end, { silent = true, desc = "InstantMate: Close panel and end session" })
    table.insert(registered_keymaps, { mode = "n", lhs = km.close })
  end
end

---@param cfg InstantMateConfig
local function apply_persisted_state(cfg)
  if not cfg or cfg.persist_selection == false then
    return
  end
  local persisted = state_mod.load(cfg)
  for agent_name, sel in pairs(persisted.agents or {}) do
    cfg.agents = cfg.agents or {}
    cfg.agents[agent_name] = cfg.agents[agent_name] or {}
    cfg.agents[agent_name].model = sel.model
    cfg.agents[agent_name].effort = sel.effort
  end

  if persisted.selected_agent and persisted.selected_agent ~= "" then
    local adapter = adapters.get(persisted.selected_agent)
    local agent_cfg = cfg.agents and cfg.agents[persisted.selected_agent]
    if adapter and adapter.is_available(agent_cfg) then
      cfg.default_agent = persisted.selected_agent
    end
  end
end

---@param agent_name string
---@param cfg InstantMateConfig
local function persist_default_agent(agent_name, cfg)
  cfg.default_agent = agent_name
  local stored = (agent_name ~= "auto") and agent_name or nil
  local saved, save_err = state_mod.set_selected_agent(stored, cfg)
  if not saved and save_err then
    vim.notify("instant-mate: failed to persist agent selection: " .. tostring(save_err), vim.log.levels.WARN)
  end
end

---@param opts? table
---@return InstantMateConfig
function M.setup(opts)
  local cfg = config.setup(opts)
  apply_persisted_state(cfg)
  apply_global_keymaps(cfg)
  return cfg
end

---@param adapter InstantMateAdapter
---@param origin_win integer
---@param ctx InstantMateContext
---@return InstantMateSession
local function start_session(adapter, origin_win, ctx)
  local cfg = config.get()
  local sess
  sess = session_mod.create({
    cfg = cfg,
    origin_win = origin_win,
    adapter = adapter,
    context = ctx,
    on_select_model = function()
      M.select_model()
    end,
    on_closed = function()
      if active_session == sess then
        active_session = nil
      end
    end,
  })
  active_session = sess
  return sess
end

---@param opts? { agent?: string, range?: { start_line: integer, end_line: integer } }
---@return InstantMateSession?
function M.toggle(opts)
  opts = opts or {}
  local cfg = config.get()
  local cur_win = vim.api.nvim_get_current_win()
  local is_visual = (opts.range ~= nil) or context_mod.is_visual_mode()

  if active_session and active_session:is_open() then
    -- Explicit agent argument (e.g. :InstantMate codex) switches and persists default agent
    if opts.agent and opts.agent ~= "" then
      local requested_adapter, resolve_err = adapters.resolve(opts.agent, cfg)
      if not requested_adapter then
        vim.notify("instant-mate: " .. tostring(resolve_err), vim.log.levels.ERROR)
        return active_session
      end

      if opts.agent == "auto" then
        persist_default_agent("auto", cfg)
      else
        persist_default_agent(requested_adapter.name, cfg)
      end

      local new_ctx = nil
      if not active_session:is_panel_win(cur_win) then
        active_session:set_origin_win(cur_win)
        if is_visual then
          new_ctx = context_mod.capture({
            winid = cur_win,
            range = opts.range,
            visual = opts.range == nil,
          })
          exit_visual_mode()
        end
      end

      if active_session.adapter.name ~= requested_adapter.name then
        local target_cfg = (cfg.agents and cfg.agents[requested_adapter.name]) or {}
        active_session:switch_agent(requested_adapter, target_cfg, new_ctx)
      elseif new_ctx then
        active_session:attach_context(new_ctx)
      else
        active_session.ui:focus_input(true)
      end
      return active_session
    end

    if active_session:is_panel_win(cur_win) then
      active_session.ui:focus_origin()
      return active_session
    end

    active_session:set_origin_win(cur_win)

    if is_visual then
      local ctx = context_mod.capture({
        winid = cur_win,
        range = opts.range,
        visual = opts.range == nil,
      })
      exit_visual_mode()
      active_session:attach_context(ctx)
    else
      active_session.ui:focus_input(true)
    end
    return active_session
  end

  -- Clean stale reference if windows were closed externally
  active_session = nil

  local ctx = context_mod.capture({
    winid = cur_win,
    range = opts.range,
    visual = is_visual and opts.range == nil,
  })
  exit_visual_mode()

  local adapter, err = adapters.resolve(opts.agent, cfg)
  if not adapter then
    vim.notify("instant-mate: " .. tostring(err), vim.log.levels.ERROR)
    return nil
  end

  if opts.agent and opts.agent ~= "" then
    if opts.agent == "auto" then
      persist_default_agent("auto", cfg)
    else
      persist_default_agent(adapter.name, cfg)
    end
  end

  return start_session(adapter, cur_win, ctx)
end

M.open = M.toggle

---@param opts? { range?: { start_line: integer, end_line: integer } }
function M.select_agent(opts)
  opts = opts or {}
  local cfg = config.get()
  local cur_win = vim.api.nvim_get_current_win()

  local origin_win = cur_win
  if active_session and active_session:is_open() and active_session:is_panel_win(cur_win) then
    if active_session.origin_win and vim.api.nvim_win_is_valid(active_session.origin_win) then
      origin_win = active_session.origin_win
    end
  end

  local is_visual = (opts.range ~= nil) or context_mod.is_visual_mode()
  local captured_ctx = context_mod.capture({
    winid = origin_win,
    range = opts.range,
    visual = is_visual and opts.range == nil,
  })
  exit_visual_mode()

  local available = adapters.list_available(cfg)
  if #available == 0 then
    vim.notify("instant-mate: no supported coding agent CLI found in PATH", vim.log.levels.ERROR)
    return
  end

  vim.ui.select(available, {
    prompt = "Select instant-mate agent:",
    format_item = function(item)
      local agent_cfg = cfg.agents and cfg.agents[item.name]
      local bin = (agent_cfg and agent_cfg.cmd) or item.binary or item.name
      local label = session_mod.format_agent_label(bin, agent_cfg and agent_cfg.model, agent_cfg and agent_cfg.effort)
      return string.format("%s [%s]", item.display_name or item.name, label)
    end,
  }, function(choice)
    if not choice then
      return
    end
    persist_default_agent(choice.name, cfg)
    if active_session and active_session:is_open() then
      if active_session.adapter.name == choice.name then
        if is_visual then
          active_session:attach_context(captured_ctx)
        else
          active_session.ui:focus_input(true)
        end
      else
        local target_cfg = (cfg.agents and cfg.agents[choice.name]) or {}
        active_session:switch_agent(choice, target_cfg, is_visual and captured_ctx or nil)
      end
      return
    end
    start_session(choice, origin_win, captured_ctx)
  end)
end

---@param opts? { agent?: string }
---@return InstantMatePickerHandle?
function M.select_model(opts)
  opts = opts or {}
  local cfg = config.get()

  local has_active = active_session ~= nil and active_session:is_open()
  if has_active and active_session:is_streaming() then
    vim.notify("instant-mate: cannot switch agent/model/effort while streaming (press <C-c> first)", vim.log.levels.WARN)
    return nil
  end

  local available = adapters.list_available(cfg)
  if #available == 0 then
    vim.notify("instant-mate: no supported coding agent CLI found in PATH", vim.log.levels.ERROR)
    return nil
  end

  local initial_adapter = nil
  if opts.agent and opts.agent ~= "" then
    local resolved, err = adapters.resolve(opts.agent, cfg)
    if not resolved then
      vim.notify("instant-mate: " .. tostring(err), vim.log.levels.ERROR)
      return nil
    end
    initial_adapter = resolved
  elseif has_active then
    initial_adapter = active_session.adapter
  else
    local resolved = adapters.resolve(nil, cfg)
    initial_adapter = resolved or available[1]
  end

  -- Build entries for all installed agents, ensuring initial_adapter is included.
  cfg.agents = cfg.agents or {}
  local entries = {}
  local seen = {}
  local function push_adapter(ad)
    if not ad or seen[ad.name] then
      return
    end
    seen[ad.name] = true
    cfg.agents[ad.name] = cfg.agents[ad.name] or {}
    local is_live = has_active and active_session.adapter.name == ad.name
    local ag_cfg = is_live and active_session.agent_config or cfg.agents[ad.name]
    table.insert(entries, {
      name = ad.name,
      display_name = ad.display_name or ad.name,
      adapter = ad,
      agent_config = vim.deepcopy(ag_cfg),
      current_model = ag_cfg.model,
      current_effort = ag_cfg.effort,
    })
  end

  for _, ad in ipairs(available) do
    push_adapter(ad)
  end
  push_adapter(initial_adapter)

  local cwd = has_active and active_session.context and active_session.context.cwd or vim.fn.getcwd()

  return picker.open({
    agents = entries,
    initial_agent = initial_adapter.name,
    cwd = cwd,
    on_confirm = function(choice)
      local chosen_name = choice.agent or initial_adapter.name
      local chosen_adapter = adapters.get(chosen_name) or initial_adapter
      local clean_model = (type(choice.model) == "string" and choice.model ~= "") and choice.model or nil
      local clean_effort = (type(choice.effort) == "string" and choice.effort ~= "" and choice.effort ~= "default")
          and choice.effort
        or nil

      cfg.default_agent = chosen_adapter.name
      cfg.agents[chosen_adapter.name] = cfg.agents[chosen_adapter.name] or {}
      cfg.agents[chosen_adapter.name].model = clean_model
      cfg.agents[chosen_adapter.name].effort = clean_effort

      local saved, save_err = state_mod.set_selection(chosen_adapter.name, clean_model, clean_effort, cfg)
      if not saved and save_err then
        vim.notify("instant-mate: failed to persist selection: " .. tostring(save_err), vim.log.levels.WARN)
      end

      if active_session and active_session:is_open() then
        if active_session.adapter.name == chosen_adapter.name then
          active_session:set_model_effort(clean_model, clean_effort)
        else
          active_session:switch_agent(chosen_adapter, cfg.agents[chosen_adapter.name])
        end
      else
        local label = session_mod.format_agent_label(
          chosen_adapter.display_name or chosen_adapter.name,
          clean_model,
          clean_effort
        )
        vim.notify("instant-mate: default set to " .. label, vim.log.levels.INFO)
      end
    end,
  })
end

---@param opts? { opener?: fun(path: string): any, string? }
---@return boolean ok, string? path_or_err
function M.open_preview(opts)
  if not (active_session and active_session:is_open() and active_session.ui) then
    vim.notify("instant-mate: no active session to preview", vim.log.levels.INFO)
    return false, "no active session to preview"
  end
  return active_session.ui:open_preview(opts)
end

---@return boolean enabled
function M.toggle_line_numbers()
  local cfg = config.get()
  local next_state
  if active_session and active_session:is_open() and active_session.ui then
    next_state = active_session.ui:toggle_line_numbers()
  else
    next_state = not (cfg.ui.output_number ~= false)
  end
  cfg.ui.output_number = next_state
  return next_state
end

function M.close()
  if active_session then
    local sess = active_session
    active_session = nil
    sess:close()
  end
end

---@return InstantMateSession?
function M.get_session()
  if active_session and not active_session:is_open() then
    active_session = nil
  end
  return active_session
end

return M
