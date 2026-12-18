local context_mod = require("instant-mate.context")
local ui_mod = require("instant-mate.ui")

local M = {}

local next_session_id = 0

---@param base_label string
---@param model? string
---@param effort? string
---@return string
function M.format_agent_label(base_label, model, effort)
  local m = (type(model) == "string" and model ~= "") and model or nil
  local e = (type(effort) == "string" and effort ~= "" and effort ~= "default") and effort or nil
  if not m and not e then
    return base_label
  end
  if m and e then
    local suffix = "-" .. e:lower()
    if m:lower():sub(-#suffix) == suffix then
      m = m:sub(1, #m - #suffix)
    end
    return string.format("%s:%s/%s", base_label, m, e)
  end
  if m then
    return string.format("%s:%s", base_label, m)
  end
  return string.format("%s:%s", base_label, e)
end

---@alias InstantMateSessionState "idle"|"streaming"|"tool_running"|"closed"

---@class InstantMateSession
---@field id integer
---@field state InstantMateSessionState
---@field cfg InstantMateConfig
---@field origin_win integer
---@field adapter InstantMateAdapter
---@field agent_config InstantMateAgentConfig
---@field adapter_session InstantMateAdapterSession
---@field ui InstantMateUI
---@field context InstantMateContext
---@field pending_context? InstantMateContext
---@field first_turn_sent boolean
---@field turn_count integer
---@field _base_agent_label string
---@field _session_cwd string
---@field _last_sent_signature? string
---@field _force_send_pending boolean
---@field _editor_dirty boolean
---@field _augroup? integer
---@field _on_closed? fun()
local Session = {}
Session.__index = Session

---@param opts { cfg: InstantMateConfig, origin_win: integer, adapter: InstantMateAdapter, context: InstantMateContext, on_closed?: fun(), on_select_model?: fun() }
---@return InstantMateSession
function M.create(opts)
  next_session_id = next_session_id + 1
  local cfg = opts.cfg
  local adapter = opts.adapter
  local initial_ctx = opts.context
  local agent_cfg = vim.deepcopy((cfg.agents and cfg.agents[adapter.name]) or {})

  local adapter_session = adapter.create_session({
    cwd = initial_ctx.cwd,
    permission_mode = cfg.permission_mode,
    agent_config = agent_cfg,
  })

  local base_agent_label = agent_cfg.cmd or adapter.binary or adapter.name

  local self = setmetatable({
    id = next_session_id,
    state = "idle",
    cfg = cfg,
    origin_win = opts.origin_win,
    adapter = adapter,
    agent_config = agent_cfg,
    adapter_session = adapter_session,
    ui = nil,
    context = initial_ctx,
    pending_context = initial_ctx,
    first_turn_sent = false,
    turn_count = 0,
    _base_agent_label = base_agent_label,
    _session_cwd = initial_ctx.cwd,
    _last_sent_signature = nil,
    _force_send_pending = true,
    _editor_dirty = false,
    _augroup = nil,
    _on_closed = opts.on_closed,
  }, Session)

  local agent_label = M.format_agent_label(base_agent_label, agent_cfg.model, agent_cfg.effort)
  local context_label = context_mod.format_label(initial_ctx)

  self.ui = ui_mod.create({
    cfg = cfg,
    origin_win = opts.origin_win,
    agent_label = agent_label,
    context_label = context_label,
    callbacks = {
      on_submit = function(text)
        self:submit(text)
      end,
      on_cancel = function()
        self:cancel()
      end,
      on_close = function(closed_win)
        self:close(closed_win)
      end,
      on_select_model = function()
        if opts.on_select_model then
          opts.on_select_model()
        end
      end,
      get_cwd = function()
        return (self.context and self.context.cwd) or self._session_cwd or vim.fn.getcwd()
      end,
      is_streaming = function()
        return self:is_streaming()
      end,
    },
  })

  self:_setup_context_tracking()
  self.ui:focus_input(true)
  return self
end

---@param winid? integer
---@return boolean
function Session:_is_trackable_editor_win(winid)
  if not winid or self:is_panel_win(winid) then
    return false
  end
  return context_mod.is_trackable_win(winid)
end

---@param winid integer
---@param ev_name? string
function Session:_sync_from_editor_win(winid, ev_name)
  if self.state == "closed" or not self.cfg.context.track_cursor then
    return
  end
  if not self:_is_trackable_editor_win(winid) then
    return
  end

  self:set_origin_win(winid)

  if context_mod.is_visual_mode() then
    local ctx = context_mod.capture({ winid = winid, visual = true })
    self.context = ctx
    self.pending_context = ctx
    self._force_send_pending = false
    self._editor_dirty = false
    if self.ui and self.ui:is_open() then
      self.ui:set_context_label(context_mod.format_label(ctx))
    end
    return
  end

  -- When exiting Visual mode via <C-w>l, mouse click into the panel, or nvim_set_current_win,
  -- Neovim fires ModeChanged before switching focus to the panel. Defer clearing pending_context
  -- until the current tick settles: if focus stayed in the editor (e.g. user pressed <Esc>),
  -- revert to cursor context; if focus moved into the panel, keep the Visual selection pinned.
  if ev_name == "ModeChanged" and self.pending_context and self.pending_context.selection then
    local pinned = self.pending_context
    vim.schedule(function()
      if self.state == "closed" or self.pending_context ~= pinned then
        return
      end
      local cur = vim.api.nvim_get_current_win()
      if self:_is_trackable_editor_win(cur) and not context_mod.is_visual_mode() then
        self.pending_context = nil
        self._force_send_pending = false
        self._editor_dirty = true
        if self.ui and self.ui:is_open() then
          local label = context_mod.capture_label(cur, self._session_cwd)
          if label ~= "" then
            self.ui:set_context_label(label)
          end
        end
      end
    end)
    return
  end

  self._editor_dirty = true
  self.pending_context = nil
  self._force_send_pending = false

  if self.ui and self.ui:is_open() then
    local label = context_mod.capture_label(winid, self._session_cwd)
    if label ~= "" then
      self.ui:set_context_label(label)
    end
  end
end

function Session:_setup_context_tracking()
  if not self.cfg.context.track_cursor then
    return
  end

  local group = vim.api.nvim_create_augroup("InstantMateSession_" .. tostring(self.id), { clear = true })
  self._augroup = group

  vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter", "CursorMoved", "ModeChanged" }, {
    group = group,
    callback = function(ev)
      if self.state == "closed" then
        return
      end
      local winid = vim.api.nvim_get_current_win()
      self:_sync_from_editor_win(winid, ev and ev.event or nil)
    end,
  })
end

---@return boolean
function Session:is_open()
  return self.state ~= "closed" and self.ui ~= nil and self.ui:is_open()
end

---@return boolean
function Session:is_streaming()
  return self.state == "streaming" or self.state == "tool_running"
end

---@param winid? integer
---@return boolean
function Session:is_panel_win(winid)
  return self.ui ~= nil and self.ui:is_panel_win(winid)
end

---@param origin_win integer
function Session:set_origin_win(origin_win)
  if origin_win and vim.api.nvim_win_is_valid(origin_win) and not self:is_panel_win(origin_win) then
    self.origin_win = origin_win
    if self.ui then
      self.ui.origin_win = origin_win
    end
  end
end

---@param model? string
---@param effort? string
---@return boolean
function Session:set_model_effort(model, effort)
  if self.state == "closed" then
    return false
  end
  if self:is_streaming() then
    vim.notify("instant-mate: cannot switch model/effort while streaming (press <C-c> first)", vim.log.levels.WARN)
    return false
  end

  local clean_model = (type(model) == "string" and model ~= "") and model or nil
  local clean_effort = (type(effort) == "string" and effort ~= "" and effort ~= "default") and effort or nil

  self.agent_config.model = clean_model
  self.agent_config.effort = clean_effort

  if self.adapter_session and type(self.adapter_session.update_config) == "function" then
    self.adapter_session:update_config(self.agent_config)
  end

  local new_label = M.format_agent_label(self._base_agent_label, clean_model, clean_effort)
  if self.ui and self.ui:is_open() then
    self.ui:set_agent_label(new_label)
    local desc
    if clean_model and clean_effort then
      desc = string.format("%s (effort: %s)", clean_model, clean_effort)
    elseif clean_model then
      desc = clean_model
    elseif clean_effort then
      desc = string.format("Default (CLI) (effort: %s)", clean_effort)
    else
      desc = "Default (CLI)"
    end
    if self.first_turn_sent then
      self.ui:append_notice("Switched model: " .. desc)
    end
    self.ui:focus_input(true)
  end

  return true
end

---@param new_adapter InstantMateAdapter
---@param new_agent_cfg? InstantMateAgentConfig
---@param new_ctx? InstantMateContext
---@return boolean
function Session:switch_agent(new_adapter, new_agent_cfg, new_ctx)
  if self.state == "closed" then
    return false
  end
  if self:is_streaming() then
    vim.notify("instant-mate: cannot switch agent while streaming (press <C-c> first)", vim.log.levels.WARN)
    return false
  end

  local had_previous_turns = self.turn_count > 0

  if self.adapter_session then
    pcall(function()
      self.adapter_session:close()
    end)
  end

  local agent_cfg = vim.deepcopy(new_agent_cfg or {})
  local clean_model = (type(agent_cfg.model) == "string" and agent_cfg.model ~= "") and agent_cfg.model or nil
  local clean_effort = (type(agent_cfg.effort) == "string" and agent_cfg.effort ~= "" and agent_cfg.effort ~= "default")
      and agent_cfg.effort
    or nil
  agent_cfg.model = clean_model
  agent_cfg.effort = clean_effort

  local target_ctx = new_ctx
  if not target_ctx then
    if self.pending_context and self.pending_context.selection then
      target_ctx = self.pending_context
    elseif self:_is_trackable_editor_win(self.origin_win) then
      target_ctx = context_mod.capture({ winid = self.origin_win })
    else
      target_ctx = self.context
    end
  end

  self.adapter = new_adapter
  self.agent_config = agent_cfg
  self._base_agent_label = agent_cfg.cmd or new_adapter.binary or new_adapter.name
  self.context = target_ctx
  self.pending_context = target_ctx
  self._session_cwd = target_ctx.cwd
  self._last_sent_signature = nil
  self._force_send_pending = true
  self._editor_dirty = false
  self.first_turn_sent = false
  -- Bump turn_count to invalidate any late callbacks from the closed adapter session.
  self.turn_count = self.turn_count + 1

  self.adapter_session = new_adapter.create_session({
    cwd = target_ctx.cwd,
    permission_mode = self.cfg.permission_mode,
    agent_config = agent_cfg,
  })

  local new_label = M.format_agent_label(self._base_agent_label, clean_model, clean_effort)
  if self.ui and self.ui:is_open() then
    self.ui:set_agent_label(new_label)
    self.ui:set_context_label(context_mod.format_label(target_ctx))
    if had_previous_turns then
      local display = new_adapter.display_name or new_adapter.name
      local detail = M.format_agent_label(display, clean_model, clean_effort)
      self.ui:append_notice("Switched agent to " .. detail .. " (new session)")
    end
    self.ui:focus_input(true)
  end

  return true
end

---@param ctx InstantMateContext
function Session:attach_context(ctx)
  if self.state == "closed" then
    return
  end
  self.context = ctx
  self.pending_context = ctx
  self._force_send_pending = true
  self._editor_dirty = false
  local label = context_mod.format_label(ctx)
  self.ui:set_context_label(label)
  if self.first_turn_sent then
    self.ui:append_notice("Attached context: " .. label)
  end
  self.ui:focus_input(true)
end

---@return InstantMateContext?
function Session:_resolve_context_for_submit()
  if self.pending_context then
    local ctx = self.pending_context
    local force = self._force_send_pending or not self.first_turn_sent
    self.pending_context = nil
    self._force_send_pending = false
    self._editor_dirty = false

    local sig = context_mod.signature(ctx)
    if force or sig ~= self._last_sent_signature then
      self._last_sent_signature = sig
      return ctx
    end
    return nil
  end

  if self._editor_dirty and self.cfg.context.track_cursor and self:_is_trackable_editor_win(self.origin_win) then
    self._editor_dirty = false
    local fresh = context_mod.capture({ winid = self.origin_win })
    self.context = fresh
    if self.ui and self.ui:is_open() then
      self.ui:set_context_label(context_mod.format_label(fresh))
    end
    local sig = context_mod.signature(fresh)
    if sig ~= self._last_sent_signature then
      self._last_sent_signature = sig
      return fresh
    end
  end

  return nil
end

---@param text string
function Session:submit(text)
  if self.state == "closed" or self:is_streaming() then
    return
  end
  local trimmed = vim.trim(text or "")
  if trimmed == "" then
    return
  end

  local ctx_to_send = self:_resolve_context_for_submit()
  local is_followup = self.first_turn_sent
  local full_prompt
  local attached_label = nil

  if ctx_to_send then
    full_prompt = context_mod.format_prompt(ctx_to_send, trimmed, {
      followup_attachment = is_followup,
    })
    attached_label = context_mod.format_label(ctx_to_send)
  else
    full_prompt = trimmed
  end

  self.first_turn_sent = true
  self.turn_count = self.turn_count + 1
  local active_turn = self.turn_count

  self.ui:append_user_turn(trimmed, attached_label)
  self.ui:begin_assistant_turn(self.adapter.display_name or self.adapter.name)

  self.state = "streaming"
  self.ui:start_spinner("")

  self.adapter_session:send(full_prompt, {
    on_text_delta = function(delta)
      if self.state == "closed" or self.turn_count ~= active_turn or not self:is_streaming() then
        return
      end
      if self.state == "tool_running" then
        self.state = "streaming"
        self.ui:set_status("")
      end
      self.ui:append_text(delta)
    end,
    on_tool_event = function(ev)
      if self.state == "closed" or self.turn_count ~= active_turn or not self:is_streaming() then
        return
      end
      if ev.status == "running" then
        self.state = "tool_running"
        local tool_status = ev.detail and (ev.name .. " " .. ev.detail) or ev.name
        self.ui:set_status(tool_status)
        self.ui:append_tool_event(ev)
      else
        self.state = "streaming"
        self.ui:set_status("")
      end
    end,
    on_error = function(err)
      if self.state == "closed" or self.turn_count ~= active_turn then
        return
      end
      self.state = "idle"
      self.ui:stop_spinner()
      self.ui:append_error(err)
    end,
    on_done = function(_meta)
      if self.state == "closed" or self.turn_count ~= active_turn then
        return
      end
      self.state = "idle"
      self.ui:stop_spinner()
    end,
  })
end

function Session:cancel()
  if not self:is_streaming() then
    return
  end
  self.state = "idle"
  self.adapter_session:cancel()
  self.ui:stop_spinner()
  self.ui:append_notice("Generation cancelled")
end

---@param already_closed_win? integer
function Session:close(already_closed_win)
  if self.state == "closed" then
    return
  end
  self.state = "closed"

  if self._augroup then
    pcall(vim.api.nvim_del_augroup_by_id, self._augroup)
    self._augroup = nil
  end

  if self.adapter_session then
    pcall(function()
      self.adapter_session:close()
    end)
  end

  if self.ui then
    self.ui:close(already_closed_win)
  end

  if self._on_closed then
    local cb = self._on_closed
    self._on_closed = nil
    cb()
  end
end

return M
