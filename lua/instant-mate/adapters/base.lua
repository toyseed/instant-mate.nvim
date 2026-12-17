local uv = vim.uv or vim.loop

local M = {}

---@class InstantMateToolEvent
---@field status "running"|"done"
---@field name string
---@field detail? string

---@class InstantMateStreamCallbacks
---@field on_text_delta? fun(delta: string)
---@field on_tool_event? fun(ev: InstantMateToolEvent)
---@field on_session_id? fun(session_id: string)
---@field on_error? fun(err: string)
---@field on_done? fun(meta?: table)

---@class InstantMateSessionOpts
---@field cwd string
---@field permission_mode "readonly"|"edit"
---@field agent_config InstantMateAgentConfig

---@class InstantMateAdapterSession
---@field send fun(self: InstantMateAdapterSession, prompt: string, callbacks: InstantMateStreamCallbacks)
---@field cancel fun(self: InstantMateAdapterSession)
---@field close fun(self: InstantMateAdapterSession)
---@field get_session_id? fun(self: InstantMateAdapterSession): string?

---@class InstantMateAdapter
---@field name string
---@field display_name string
---@field binary string
---@field is_available fun(agent_cfg?: InstantMateAgentConfig): boolean, string?
---@field create_session fun(opts: InstantMateSessionOpts): InstantMateAdapterSession

---@class InstantMateProcessHandle
---@field write fun(self: InstantMateProcessHandle, data: string): boolean
---@field shutdown_stdin fun(self: InstantMateProcessHandle)
---@field terminate fun(self: InstantMateProcessHandle, grace_ms?: integer)
---@field is_alive fun(self: InstantMateProcessHandle): boolean

---@param cmd string
---@return boolean, string?
function M.is_executable(cmd)
  if type(cmd) ~= "string" or cmd == "" then
    return false, "empty binary command"
  end
  if vim.fn.executable(cmd) == 1 then
    return true, nil
  end
  return false, string.format("CLI binary '%s' not found in PATH", cmd)
end

---@param on_line fun(line: string)
---@return { push: fun(chunk: string), flush: fun() }
function M.create_line_buffer(on_line)
  local pending = ""

  local function emit_line(raw)
    local line = raw:gsub("\r$", "")
    if line ~= "" then
      on_line(line)
    end
  end

  return {
    push = function(chunk)
      if not chunk or chunk == "" then
        return
      end
      pending = pending .. chunk
      while true do
        local nl = pending:find("\n", 1, true)
        if not nl then
          break
        end
        local line = pending:sub(1, nl - 1)
        pending = pending:sub(nl + 1)
        emit_line(line)
      end
    end,
    flush = function()
      if pending ~= "" then
        local tail = pending
        pending = ""
        emit_line(tail)
      end
    end,
  }
end

---@param line string
---@return table?, string?
function M.decode_json(line)
  local ok, decoded = pcall(vim.json.decode, line)
  if not ok then
    return nil, tostring(decoded)
  end
  if type(decoded) ~= "table" then
    return nil, "decoded JSON is not an object"
  end
  return decoded, nil
end

---@param path? string
---@param cwd? string
---@return string?
function M.relativize_path(path, cwd)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  if type(cwd) ~= "string" or cwd == "" then
    return path
  end
  local norm_cwd = cwd:gsub("/+$", "")
  local prefix = norm_cwd .. "/"
  if path:sub(1, #prefix) == prefix then
    return path:sub(#prefix + 1)
  end
  return path
end

---@param handle userdata?
local function safe_close(handle)
  if handle and not handle:is_closing() then
    pcall(function()
      handle:close()
    end)
  end
end

---@param opts { cmd: string, args: string[], cwd?: string, on_stdout?: fun(chunk: string), on_stderr?: fun(chunk: string), on_exit?: fun(code: integer, signal: integer) }
---@return InstantMateProcessHandle?, string?
function M.spawn_process(opts)
  local stdin = uv.new_pipe(false)
  local stdout = uv.new_pipe(false)
  local stderr = uv.new_pipe(false)

  local exited = false
  local kill_timer = nil
  local proc_handle = nil

  local function cleanup_pipes()
    if kill_timer then
      pcall(function()
        kill_timer:stop()
      end)
      safe_close(kill_timer)
      kill_timer = nil
    end
    safe_close(stdin)
    safe_close(stdout)
    safe_close(stderr)
    safe_close(proc_handle)
  end

  local spawn_opts = {
    args = opts.args or {},
    cwd = opts.cwd,
    stdio = { stdin, stdout, stderr },
    -- Inherit environment variables untouched (auth-agnostic by design).
  }

  local handle, pid_or_err = uv.spawn(opts.cmd, spawn_opts, function(code, signal)
    exited = true
    vim.schedule(function()
      cleanup_pipes()
      if opts.on_exit then
        opts.on_exit(code or 0, signal or 0)
      end
    end)
  end)

  if not handle then
    cleanup_pipes()
    return nil, string.format("Failed to spawn '%s': %s", opts.cmd, tostring(pid_or_err))
  end

  proc_handle = handle

  stdout:read_start(function(err, data)
    if err then
      return
    end
    if data and opts.on_stdout then
      vim.schedule(function()
        opts.on_stdout(data)
      end)
    end
  end)

  stderr:read_start(function(err, data)
    if err then
      return
    end
    if data and opts.on_stderr then
      vim.schedule(function()
        opts.on_stderr(data)
      end)
    end
  end)

  ---@type InstantMateProcessHandle
  local proc = {}

  function proc:write(data)
    if exited or not stdin or stdin:is_closing() then
      return false
    end
    local ok = pcall(function()
      stdin:write(data)
    end)
    return ok
  end

  function proc:shutdown_stdin()
    if not stdin or stdin:is_closing() then
      return
    end
    pcall(function()
      stdin:shutdown(function()
        safe_close(stdin)
      end)
    end)
  end

  function proc:is_alive()
    return not exited and proc_handle ~= nil and not proc_handle:is_closing()
  end

  function proc:terminate(grace_ms)
    grace_ms = grace_ms or 500
    if exited or not proc_handle or proc_handle:is_closing() then
      cleanup_pipes()
      return
    end

    pcall(function()
      proc_handle:kill("sigterm")
    end)

    if kill_timer then
      return
    end

    kill_timer = uv.new_timer()
    if kill_timer then
      kill_timer:start(grace_ms, 0, function()
        if not exited and proc_handle and not proc_handle:is_closing() then
          pcall(function()
            proc_handle:kill("sigkill")
          end)
        end
        if kill_timer then
          pcall(function()
            kill_timer:stop()
          end)
          safe_close(kill_timer)
          kill_timer = nil
        end
      end)
    end
  end

  return proc, nil
end

return M
