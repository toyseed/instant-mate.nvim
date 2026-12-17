local context_mod = require("instant-mate.context")
local ui_mod = require("instant-mate.ui")

local M = {}

---@alias InstantMateSessionState "idle"|"streaming"|"tool_running"|"closed"

---@class InstantMateSession
---@field state InstantMateSessionState
---@field cfg InstantMateConfig
---@field origin_win integer
---@field adapter InstantMateAdapter
---@field adapter_session InstantMateAdapterSession
---@field ui InstantMateUI
---@field context InstantMateContext
---@field pending_context? InstantMateContext
---@field first_turn_sent boolean
---@field turn_count integer
---@field _on_closed? fun()
local Session = {}
Session.__index = Session

---@param opts { cfg: InstantMateConfig, origin_win: integer, adapter: InstantMateAdapter, context: InstantMateContext, on_closed?: fun() }
---@return InstantMateSession
function M.create(opts)
  local cfg = opts.cfg
  local adapter = opts.adapter
  local initial_ctx = opts.context
  local agent_cfg = (cfg.agents and cfg.agents[adapter.name]) or {}

  local adapter_session = adapter.create_session({
    cwd = initial_ctx.cwd,
    permission_mode = cfg.permission_mode,
    agent_config = agent_cfg,
  })

  local self = setmetatable({
    state = "idle",
    cfg = cfg,
    origin_win = opts.origin_win,
    adapter = adapter,
    adapter_session = adapter_session,
    ui = nil,
    context = initial_ctx,
    pending_context = initial_ctx,
    first_turn_sent = false,
    turn_count = 0,
    _on_closed = opts.on_closed,
  }, Session)

  local agent_label = agent_cfg.cmd or adapter.binary or adapter.name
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
      is_streaming = function()
        return self:is_streaming()
      end,
    },
  })

  self.ui:focus_input(true)
  return self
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

---@param ctx InstantMateContext
function Session:attach_context(ctx)
  if self.state == "closed" then
    return
  end
  self.context = ctx
  self.pending_context = ctx
  local label = context_mod.format_label(ctx)
  self.ui:set_context_label(label)
  if self.first_turn_sent then
    self.ui:append_notice("Attached context: " .. label)
  end
  self.ui:focus_input(true)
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

  local ctx_to_send = self.pending_context
  local is_followup = self.first_turn_sent
  local full_prompt
  local attached_label = nil

  if ctx_to_send then
    full_prompt = context_mod.format_prompt(ctx_to_send, trimmed, {
      followup_attachment = is_followup,
    })
    attached_label = context_mod.format_label(ctx_to_send)
    self.pending_context = nil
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
