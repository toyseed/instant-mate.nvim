local adapters = require("instant-mate.adapters")
local config = require("instant-mate.config")

local M = {}

function M.check()
  vim.health.start("instant-mate.nvim")

  -- 1. Neovim version check (>= 0.10.0)
  if vim.fn.has("nvim-0.10") == 1 then
    local v = vim.version()
    vim.health.ok(string.format("Neovim v%d.%d.%d (>= 0.10.0 required)", v.major, v.minor, v.patch))
  else
    vim.health.error("Neovim >= 0.10.0 is required")
  end

  local cfg = config.get()

  -- 2. CLI availability check
  local check_order = {}
  local seen = {}
  for _, name in ipairs(cfg.agent_priority or {}) do
    seen[name] = true
    table.insert(check_order, name)
  end
  for name in pairs(cfg.agents or {}) do
    if not seen[name] then
      seen[name] = true
      table.insert(check_order, name)
    end
  end

  for _, name in ipairs(check_order) do
    local agent_cfg = cfg.agents and cfg.agents[name] or {}
    local cmd = agent_cfg.cmd or name
    local adapter = adapters.get(name)
    local exe_path = vim.fn.exepath(cmd)

    if adapter then
      local ok, reason = adapter.is_available(agent_cfg)
      if ok then
        vim.health.ok(string.format("Agent '%s': CLI '%s' found at %s", name, cmd, exe_path ~= "" and exe_path or cmd))
      else
        vim.health.warn(string.format("Agent '%s': %s", name, reason or ("'" .. cmd .. "' not found")))
      end
    else
      if exe_path ~= "" then
        vim.health.info(string.format("Agent '%s': CLI '%s' found at %s (adapter not registered yet)", name, cmd, exe_path))
      else
        vim.health.info(string.format("Agent '%s': CLI '%s' not found (adapter not registered yet)", name, cmd))
      end
    end
  end

  -- 3. Default agent resolution check
  local resolved, err = adapters.resolve(nil, cfg)
  if resolved then
    vim.health.ok(string.format("Resolved default agent: %s (mode: %s)", resolved.name, cfg.permission_mode))
  else
    vim.health.error(tostring(err))
  end
end

return M
