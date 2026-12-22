-- Headless Neovim test runner for instant-mate.nvim
-- Usage: nvim --headless -u NONE -l tests/run.lua

local root = vim.fn.getcwd()
vim.opt.runtimepath:prepend(root)

local T = {
  passed = 0,
  failed = 0,
  errors = {},
}

function T.assert_eq(actual, expected, msg)
  if not vim.deep_equal(actual, expected) then
    error(string.format(
      "%s\n  expected: %s\n  actual:   %s",
      msg or "assertion failed",
      vim.inspect(expected),
      vim.inspect(actual)
    ), 2)
  end
end

function T.assert_true(cond, msg)
  if not cond then
    error(msg or "expected truthy value", 2)
  end
end

function T.assert_false(cond, msg)
  if cond then
    error(msg or "expected falsy value", 2)
  end
end

function T.assert_match(str, pattern, msg)
  if type(str) ~= "string" or not str:find(pattern) then
    error(string.format(
      "%s\n  expected pattern: %s\n  actual:           %s",
      msg or "pattern match failed",
      tostring(pattern),
      vim.inspect(str)
    ), 2)
  end
end

function T.assert_error(fn, msg)
  local ok = pcall(fn)
  if ok then
    error(msg or "expected function to throw an error", 2)
  end
end

function T.test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    T.passed = T.passed + 1
    io.write(string.format("  [PASS] %s\n", name))
  else
    T.failed = T.failed + 1
    io.write(string.format("  [FAIL] %s\n         %s\n", name, tostring(err)))
    table.insert(T.errors, { name = name, err = tostring(err) })
  end
end

_G.IMTest = T

local test_files = {
  "tests/test_config.lua",
  "tests/test_context.lua",
  "tests/test_adapters.lua",
  "tests/test_ui_and_session.lua",
  "tests/test_preview.lua",
  "tests/test_picker_and_state.lua",
  "tests/test_health.lua",
}

for _, file in ipairs(test_files) do
  io.write(string.format("\n==> %s\n", file))
  dofile(root .. "/" .. file)
end

io.write(string.format("\nSummary: %d passed, %d failed\n", T.passed, T.failed))
if T.failed > 0 then
  vim.cmd("cquit 1")
end
