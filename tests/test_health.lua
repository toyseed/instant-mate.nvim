local T = _G.IMTest
local adapters = require("instant-mate.adapters")
local config = require("instant-mate.config")
local health = require("instant-mate.health")

T.test("health.check reports Neovim version and adapter status cleanly", function()
  adapters.reset_defaults()
  config.reset()

  local events = {}
  local orig = {
    start = vim.health.start,
    ok = vim.health.ok,
    warn = vim.health.warn,
    error = vim.health.error,
    info = vim.health.info,
  }

  vim.health.start = function(msg)
    table.insert(events, { kind = "start", msg = msg })
  end
  vim.health.ok = function(msg)
    table.insert(events, { kind = "ok", msg = msg })
  end
  vim.health.warn = function(msg)
    table.insert(events, { kind = "warn", msg = msg })
  end
  vim.health.error = function(msg)
    table.insert(events, { kind = "error", msg = msg })
  end
  vim.health.info = function(msg)
    table.insert(events, { kind = "info", msg = msg })
  end

  local ok, err = pcall(function()
    health.check()
  end)

  vim.health.start = orig.start
  vim.health.ok = orig.ok
  vim.health.warn = orig.warn
  vim.health.error = orig.error
  vim.health.info = orig.info

  T.assert_true(ok, err)
  T.assert_true(#events >= 3, "health emitted multiple checks")
  T.assert_eq(events[1].kind, "start")
  T.assert_eq(events[1].msg, "instant-mate.nvim")
  T.assert_eq(events[2].kind, "ok")
  T.assert_match(events[2].msg, "Neovim v")
end)
