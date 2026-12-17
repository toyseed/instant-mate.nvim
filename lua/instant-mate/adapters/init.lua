local antigravity = require("instant-mate.adapters.antigravity")
local codex = require("instant-mate.adapters.codex")

local M = {}

---@type table<string, InstantMateAdapter>
local registry = {}

---@param adapter InstantMateAdapter
function M.register(adapter)
  assert(type(adapter) == "table" and type(adapter.name) == "string" and adapter.name ~= "", "invalid adapter")
  registry[adapter.name] = adapter
end

---@param name string
function M.unregister(name)
  registry[name] = nil
end

---@param name string
---@return InstantMateAdapter?
function M.get(name)
  return registry[name]
end

---@return string[]
function M.list_names()
  local names = vim.tbl_keys(registry)
  table.sort(names)
  return names
end

---@param cfg InstantMateConfig
---@return InstantMateAdapter[]
function M.list_available(cfg)
  local available = {}
  local seen = {}

  for _, name in ipairs(cfg.agent_priority or {}) do
    local adapter = registry[name]
    if adapter then
      seen[name] = true
      local agent_cfg = cfg.agents and cfg.agents[name]
      if adapter.is_available(agent_cfg) then
        table.insert(available, adapter)
      end
    end
  end

  for _, name in ipairs(M.list_names()) do
    if not seen[name] then
      local adapter = registry[name]
      local agent_cfg = cfg.agents and cfg.agents[name]
      if adapter and adapter.is_available(agent_cfg) then
        table.insert(available, adapter)
      end
    end
  end

  return available
end

---@param preferred? string
---@param cfg InstantMateConfig
---@return InstantMateAdapter?, string?
function M.resolve(preferred, cfg)
  local target = preferred or cfg.default_agent or "auto"

  if target ~= "auto" then
    local adapter = registry[target]
    if not adapter then
      return nil, string.format("Unknown agent '%s' (registered: %s)", target, table.concat(M.list_names(), ", "))
    end
    local agent_cfg = cfg.agents and cfg.agents[target]
    local ok, reason = adapter.is_available(agent_cfg)
    if not ok then
      return nil, reason or string.format("Agent '%s' is not available", target)
    end
    return adapter, nil
  end

  local available = M.list_available(cfg)
  if #available > 0 then
    return available[1], nil
  end

  local tried = table.concat(cfg.agent_priority or M.list_names(), ", ")
  return nil, string.format("No supported coding agent CLI found in PATH (checked: %s)", tried)
end

function M.reset_defaults()
  registry = {}
  M.register(antigravity)
  M.register(codex)
end

M.reset_defaults()

return M
