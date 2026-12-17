local base = require("instant-mate.adapters.base")

local M = {
  name = "antigravity",
  display_name = "Antigravity",
  binary = "agy",
}

---@param agent_cfg? InstantMateAgentConfig
---@return boolean, string?
function M.is_available(agent_cfg)
  local cmd = (agent_cfg and agent_cfg.cmd) or M.binary
  return base.is_executable(cmd)
end

---@param opts InstantMateSessionOpts
---@param resume_id? string
---@return string, string[]
function M.build_command(opts, resume_id)
  local agent_cfg = opts.agent_config or {}
  local cmd = agent_cfg.cmd or M.binary
  local mode = (opts.permission_mode == "edit") and "accept-edits" or "plan"

  local args = {
    "--input-format",
    "stream-json",
    "--output-format",
    "stream-json",
    "--mode",
    mode,
  }

  if resume_id and resume_id ~= "" then
    table.insert(args, "--resume")
    table.insert(args, resume_id)
  end

  if agent_cfg.model and agent_cfg.model ~= "" then
    table.insert(args, "--model")
    table.insert(args, agent_cfg.model)
  end

  if type(agent_cfg.extra_args) == "table" then
    for _, arg in ipairs(agent_cfg.extra_args) do
      table.insert(args, tostring(arg))
    end
  end

  -- Note: agy's -p flag takes a prompt string argument; pass an empty prompt
  -- so --input-format stream-json reads turns from stdin NDJSON cleanly.
  table.insert(args, "-p")
  table.insert(args, "")

  return cmd, args
end

---@param prompt string
---@return string
function M.encode_input(prompt)
  return vim.json.encode({
    event = "user",
    message = {
      role = "user",
      content = prompt,
    },
  }) .. "\n"
end

---@param tool_info? table
---@param cwd? string
---@return string?
local function extract_tool_detail(tool_info, cwd)
  if type(tool_info) ~= "table" then
    return nil
  end
  local params = tool_info.parameters
  if type(params) ~= "table" then
    return nil
  end

  local raw_path = params.Path
    or params.path
    or params.AbsolutePath
    or params.DirectoryPath
    or params.SearchPath
    or params.TargetFile
    or params.file_path
  if type(raw_path) == "string" and raw_path ~= "" then
    return base.relativize_path(raw_path, cwd)
  end

  local query = params.Query or params.query or params.Pattern or params.pattern or params.CommandLine or params.command
  if type(query) == "string" and query ~= "" then
    if #query > 60 then
      return query:sub(1, 57) .. "..."
    end
    return query
  end

  return nil
end

---Pure parser for a single NDJSON line or decoded table from `agy --output-format stream-json`.
---Verified against live `agy` CLI output:
---  - `{"event":"init","conversation_id":"...","init":{...}}`
---  - `{"event":"step_update","step_update":{"conversation_id":"...","step_index":N,"state":"ACTIVE"|"DONE","step_type":"user_input"|"agent_response"|"tool","text_delta":"...","tool_name":"...","tool_info":{...}}}`
---  - `{"event":"result","result":{"conversation_id":"...","status":"SUCCESS"|"ERROR","response":"...","error":"...","num_turns":N,"usage":{...}}}`
---@param line_or_tbl string|table
---@param state table
---@param callbacks InstantMateStreamCallbacks
---@return boolean handled
function M.parse_event(line_or_tbl, state, callbacks)
  local obj = line_or_tbl
  if type(line_or_tbl) == "string" then
    local decoded = base.decode_json(line_or_tbl)
    if not decoded then
      return false
    end
    obj = decoded
  end

  if type(obj) ~= "table" or type(obj.event) ~= "string" then
    return false
  end

  local ev = obj.event

  if ev == "init" then
    if type(obj.conversation_id) == "string" and obj.conversation_id ~= "" then
      state.conversation_id = obj.conversation_id
      if callbacks.on_session_id then
        callbacks.on_session_id(obj.conversation_id)
      end
    end
    return true
  end

  if ev == "step_update" and type(obj.step_update) == "table" then
    local su = obj.step_update
    if type(su.conversation_id) == "string" and su.conversation_id ~= "" and state.conversation_id ~= su.conversation_id then
      state.conversation_id = su.conversation_id
      if callbacks.on_session_id then
        callbacks.on_session_id(su.conversation_id)
      end
    end

    if su.step_type == "agent_response" then
      if type(su.text_delta) == "string" and su.text_delta ~= "" then
        state.turn_emitted_text = true
        if callbacks.on_text_delta then
          callbacks.on_text_delta(su.text_delta)
        end
      end
    elseif su.step_type == "tool" then
      local name = su.tool_name or (type(su.tool_info) == "table" and su.tool_info.name) or "tool"
      local status = (su.state == "DONE") and "done" or "running"
      local detail = extract_tool_detail(su.tool_info, state.cwd)
      if callbacks.on_tool_event then
        callbacks.on_tool_event({
          status = status,
          name = name,
          detail = detail,
        })
      end
    end
    return true
  end

  if ev == "result" and type(obj.result) == "table" then
    local res = obj.result
    if type(res.conversation_id) == "string" and res.conversation_id ~= "" and state.conversation_id ~= res.conversation_id then
      state.conversation_id = res.conversation_id
      if callbacks.on_session_id then
        callbacks.on_session_id(res.conversation_id)
      end
    end

    if res.status == "ERROR" or (type(res.error) == "string" and res.error ~= "") then
      state.turn_active = false
      if callbacks.on_error then
        callbacks.on_error(res.error or "Antigravity returned an error")
      end
      return true
    end

    if not state.turn_emitted_text and type(res.response) == "string" and res.response ~= "" then
      state.turn_emitted_text = true
      if callbacks.on_text_delta then
        callbacks.on_text_delta(res.response)
      end
    end

    state.turn_active = false
    if callbacks.on_done then
      callbacks.on_done({
        conversation_id = state.conversation_id,
        num_turns = res.num_turns,
        usage = res.usage,
      })
    end
    return true
  end

  return false
end

---@param opts InstantMateSessionOpts
---@return InstantMateAdapterSession
function M.create_session(opts)
  local state = {
    cwd = opts.cwd,
    conversation_id = nil,
    turn_active = false,
    turn_emitted_text = false,
    closed = false,
    cancelling = false,
    stderr_lines = {},
  }

  ---@type InstantMateProcessHandle?
  local proc = nil
  ---@type InstantMateStreamCallbacks?
  local active_callbacks = nil
  local line_buf = nil

  local function ensure_process()
    if proc and proc:is_alive() then
      return true, nil
    end

    state.stderr_lines = {}
    local cmd, args = M.build_command(opts, state.conversation_id)

    line_buf = base.create_line_buffer(function(line)
      if state.closed or state.cancelling then
        return
      end
      local cb = active_callbacks or {}
      M.parse_event(line, state, cb)
    end)

    local spawned, err = base.spawn_process({
      cmd = cmd,
      args = args,
      cwd = opts.cwd,
      on_stdout = function(chunk)
        if line_buf then
          line_buf.push(chunk)
        end
      end,
      on_stderr = function(chunk)
        for line in chunk:gmatch("[^\r\n]+") do
          if #state.stderr_lines < 20 then
            table.insert(state.stderr_lines, line)
          end
        end
      end,
      on_exit = function(code, _signal)
        if line_buf then
          line_buf.flush()
        end
        proc = nil
        local was_cancelling = state.cancelling
        local was_active = state.turn_active
        local cb = active_callbacks
        state.cancelling = false
        state.turn_active = false
        active_callbacks = nil

        if state.closed or was_cancelling then
          return
        end

        if was_active and cb then
          if code ~= 0 then
            local detail = #state.stderr_lines > 0 and table.concat(state.stderr_lines, "\n")
              or string.format("agy exited with code %d", code)
            if cb.on_error then
              cb.on_error(detail)
            end
          elseif cb.on_done then
            cb.on_done({ conversation_id = state.conversation_id })
          end
        end
      end,
    })

    if not spawned then
      return false, err
    end

    proc = spawned
    return true, nil
  end

  ---@type InstantMateAdapterSession
  local session = {}

  function session:send(prompt, callbacks)
    if state.closed then
      return
    end
    state.cancelling = false
    state.turn_active = true
    state.turn_emitted_text = false
    active_callbacks = callbacks

    local ok, err = ensure_process()
    if not ok then
      state.turn_active = false
      active_callbacks = nil
      if callbacks.on_error then
        callbacks.on_error(err or "Failed to start agy")
      end
      return
    end

    local payload = M.encode_input(prompt)
    local wrote = proc and proc:write(payload)
    if not wrote then
      state.turn_active = false
      active_callbacks = nil
      if callbacks.on_error then
        callbacks.on_error("Failed to write prompt to agy stdin")
      end
    end
  end

  function session:cancel()
    if state.closed or not state.turn_active then
      return
    end
    state.cancelling = true
    state.turn_active = false
    active_callbacks = nil
    if proc then
      -- Terminate persistent process; next send() will respawn with --resume <conversation_id>.
      proc:terminate(500)
      proc = nil
    end
  end

  function session:close()
    if state.closed then
      return
    end
    state.closed = true
    state.turn_active = false
    active_callbacks = nil
    if proc then
      proc:terminate(500)
      proc = nil
    end
  end

  function session:get_session_id()
    return state.conversation_id
  end

  return session
end

return M
