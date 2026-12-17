local adapters = require("instant-mate.adapters")
local config = require("instant-mate.config")
local context_mod = require("instant-mate.context")
local session_mod = require("instant-mate.session")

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

  if type(km.close) == "string" and km.close ~= "" then
    vim.keymap.set("n", km.close, function()
      M.close()
    end, { silent = true, desc = "InstantMate: Close panel and end session" })
    table.insert(registered_keymaps, { mode = "n", lhs = km.close })
  end
end

---@param opts? table
---@return InstantMateConfig
function M.setup(opts)
  local cfg = config.setup(opts)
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
      return string.format("%s [%s]", item.display_name or item.name, bin)
    end,
  }, function(choice)
    if not choice then
      return
    end
    if active_session and active_session:is_open() then
      active_session:close()
    end
    start_session(choice, origin_win, captured_ctx)
  end)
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
