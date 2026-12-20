local base = require("instant-mate.adapters.base")

local M = {
  name = "codex",
  display_name = "Codex",
  binary = "codex",
}

---@param agent_cfg? InstantMateAgentConfig
---@return boolean, string?
function M.is_available(agent_cfg)
  local cmd = (agent_cfg and agent_cfg.cmd) or M.binary
  return base.is_executable(cmd)
end

---@param opts InstantMateSessionOpts
---@return string
local function resolve_sandbox(opts)
  local agent_cfg = opts.agent_config or {}
  if opts.permission_mode == "edit" then
    if agent_cfg.sandbox and agent_cfg.sandbox ~= "read-only" then
      return agent_cfg.sandbox
    end
    return "workspace-write"
  end
  return agent_cfg.sandbox or "read-only"
end

M.default_efforts = { "default", "minimal", "low", "medium", "high", "xhigh", "max", "ultra" }

---@type table<string, InstantMateModelItem[]>
local models_cache = {}

function M.clear_models_cache()
  models_cache = {}
end

---@param levels? table[]
---@return string[]
local function extract_efforts(levels)
  local out = { "default" }
  local seen = { default = true }
  if type(levels) == "table" then
    for _, lvl in ipairs(levels) do
      local eff = type(lvl) == "table" and (lvl.reasoningEffort or lvl.effort) or (type(lvl) == "string" and lvl or nil)
      if type(eff) == "string" and eff ~= "" and not seen[eff] then
        seen[eff] = true
        table.insert(out, eff)
      end
    end
  end
  if #out == 1 then
    return vim.deepcopy(M.default_efforts)
  end
  return out
end

---Parse Codex model catalog JSON (shared by `codex debug models` and `$CODEX_HOME/models_cache.json`).
---@param raw string
---@return InstantMateModelItem[]
function M.parse_models_catalog(raw)
  local decoded = base.decode_json(raw)
  if type(decoded) ~= "table" then
    return {}
  end
  local list = type(decoded.models) == "table" and decoded.models or (vim.islist(decoded) and decoded or nil)
  if type(list) ~= "table" then
    return {}
  end

  local visible = {}
  for _, m in ipairs(list) do
    if type(m) == "table" and type(m.slug) == "string" and m.slug ~= "" then
      if m.visibility == nil or m.visibility == "list" then
        table.insert(visible, m)
      end
    end
  end

  table.sort(visible, function(a, b)
    return (tonumber(a.priority) or 999) < (tonumber(b.priority) or 999)
  end)

  local items = {}
  local seen = {}
  for _, m in ipairs(visible) do
    if not seen[m.slug] then
      seen[m.slug] = true
      table.insert(items, {
        id = m.slug,
        label = (type(m.display_name) == "string" and m.display_name ~= "" and m.display_name) or m.slug,
        efforts = extract_efforts(m.supported_reasoning_levels),
        variants = {},
      })
    end
  end
  return items
end

M.parse_models_cache = M.parse_models_catalog

---@return InstantMateModelItem[]
local function read_local_models_cache()
  local codex_home = vim.env.CODEX_HOME
  if not codex_home or codex_home == "" then
    codex_home = vim.fn.expand("~/.codex")
  end
  local path = codex_home .. "/models_cache.json"
  local ok_read, lines = pcall(vim.fn.readfile, path)
  if not ok_read or type(lines) ~= "table" or #lines == 0 then
    return {}
  end
  return M.parse_models_catalog(table.concat(lines, "\n"))
end

---@param configured (string|table)[]
---@return InstantMateModelItem[]
local function normalize_configured_models(configured)
  local items = {}
  for _, entry in ipairs(configured) do
    if type(entry) == "string" and entry ~= "" then
      table.insert(items, {
        id = entry,
        label = entry,
        efforts = vim.deepcopy(M.default_efforts),
        variants = {},
      })
    elseif type(entry) == "table" and type(entry.id) == "string" and entry.id ~= "" then
      table.insert(items, {
        id = entry.id,
        label = entry.label or entry.id,
        efforts = entry.efforts or vim.deepcopy(M.default_efforts),
        variants = entry.variants or {},
      })
    end
  end
  return items
end

---Asynchronously fetch live models via `codex debug models` (cached per Neovim session),
---falling back to `$CODEX_HOME/models_cache.json` on failure.
---@param agent_cfg? InstantMateAgentConfig
---@param callback fun(items: InstantMateModelItem[], err?: string)
---@param opts? { force_refresh?: boolean, cwd?: string }
function M.list_models(agent_cfg, callback, opts)
  opts = opts or {}

  -- Explicit user override in setup({ agents = { codex = { models = ... } } }) wins
  if agent_cfg and type(agent_cfg.models) == "table" and #agent_cfg.models > 0 then
    callback(normalize_configured_models(agent_cfg.models), nil)
    return
  end

  local cmd = (agent_cfg and agent_cfg.cmd) or M.binary
  if not opts.force_refresh and models_cache[cmd] and #models_cache[cmd] > 0 then
    callback(vim.deepcopy(models_cache[cmd]), nil)
    return
  end

  if not base.is_executable(cmd) then
    local cached = read_local_models_cache()
    callback(cached, #cached == 0 and string.format("'%s' is not executable", cmd) or nil)
    return
  end

  local ok_sys, sys_err = pcall(vim.system, { cmd, "debug", "models" }, {
    text = true,
    cwd = opts.cwd or vim.fn.getcwd(),
  }, vim.schedule_wrap(function(res)
    local parsed = M.parse_models_catalog((res and res.stdout) or "")
    if #parsed > 0 then
      models_cache[cmd] = parsed
      callback(vim.deepcopy(parsed), nil)
      return
    end
    local fallback = read_local_models_cache()
    if #fallback > 0 then
      callback(fallback, nil)
    else
      local msg = vim.trim((res and res.stderr) or "")
      if msg == "" then
        msg = string.format("codex debug models returned no models (exit %d)", (res and res.code) or -1)
      end
      callback({}, msg)
    end
  end))

  if not ok_sys then
    local fallback = read_local_models_cache()
    callback(fallback, #fallback == 0 and tostring(sys_err) or nil)
  end
end

---@param opts InstantMateSessionOpts
---@param thread_id? string
---@return string, string[]
function M.build_command(opts, thread_id)
  local agent_cfg = opts.agent_config or {}
  local cmd = agent_cfg.cmd or M.binary
  local sandbox = resolve_sandbox(opts)

  local args = {}
  if thread_id and thread_id ~= "" then
    args = {
      "exec",
      "resume",
      "--json",
      "--skip-git-repo-check",
      "-c",
      string.format('sandbox_mode="%s"', sandbox),
    }
    if opts.permission_mode ~= "edit" then
      table.insert(args, "-c")
      table.insert(args, 'approval_policy="never"')
    end
    if agent_cfg.model and agent_cfg.model ~= "" then
      table.insert(args, "-m")
      table.insert(args, agent_cfg.model)
    end
    if agent_cfg.effort and agent_cfg.effort ~= "" and agent_cfg.effort ~= "default" then
      table.insert(args, "-c")
      table.insert(args, string.format('model_reasoning_effort="%s"', agent_cfg.effort))
    end
    if type(agent_cfg.extra_args) == "table" then
      for _, arg in ipairs(agent_cfg.extra_args) do
        table.insert(args, tostring(arg))
      end
    end
    table.insert(args, thread_id)
    table.insert(args, "-")
  else
    args = {
      "exec",
      "--json",
      "--skip-git-repo-check",
      "-s",
      sandbox,
      "-C",
      opts.cwd,
    }
    if opts.permission_mode ~= "edit" then
      table.insert(args, "-c")
      table.insert(args, 'approval_policy="never"')
    end
    if agent_cfg.model and agent_cfg.model ~= "" then
      table.insert(args, "-m")
      table.insert(args, agent_cfg.model)
    end
    if agent_cfg.effort and agent_cfg.effort ~= "" and agent_cfg.effort ~= "default" then
      table.insert(args, "-c")
      table.insert(args, string.format('model_reasoning_effort="%s"', agent_cfg.effort))
    end
    if type(agent_cfg.extra_args) == "table" then
      for _, arg in ipairs(agent_cfg.extra_args) do
        table.insert(args, tostring(arg))
      end
    end
    table.insert(args, "-")
  end

  return cmd, args
end

---@param item table
---@param cwd? string
---@return string?, string?
local function extract_tool_info(item, cwd)
  local itype = item.type
  if itype == "command_execution" then
    local cmd = item.command
    if type(cmd) == "string" and #cmd > 60 then
      cmd = cmd:sub(1, 57) .. "..."
    end
    return "shell", cmd
  elseif itype == "mcp_tool_call" then
    local name = item.tool or item.server or "mcp"
    local detail = item.server and item.tool and (item.server .. ":" .. item.tool) or nil
    return name, detail
  elseif itype == "file_change" then
    local detail = nil
    if type(item.changes) == "table" and item.changes[1] and item.changes[1].path then
      detail = base.relativize_path(item.changes[1].path, cwd)
    elseif type(item.path) == "string" then
      detail = base.relativize_path(item.path, cwd)
    end
    return "file_change", detail
  elseif itype == "web_search" then
    return "web_search", item.query
  end
  return nil, nil
end

---@param state table
---@param item table
---@param callbacks InstantMateStreamCallbacks
local function emit_agent_message_delta(state, item, callbacks)
  if type(item.delta) == "string" and item.delta ~= "" then
    state.turn_emitted_text = true
    if callbacks.on_text_delta then
      callbacks.on_text_delta(item.delta)
    end
    return
  end

  if type(item.text) ~= "string" or item.text == "" then
    return
  end

  local id = tostring(item.id or "__default__")
  local prev = state.item_text[id] or ""
  local delta = ""

  if item.text:sub(1, #prev) == prev then
    delta = item.text:sub(#prev + 1)
  else
    delta = item.text
  end

  state.item_text[id] = item.text
  if delta ~= "" then
    -- Separate distinct agent_message items cleanly if a previous message already finished.
    if prev == "" and state.completed_messages > 0 and not delta:match("^\n") then
      delta = "\n\n" .. delta
    end
    state.turn_emitted_text = true
    if callbacks.on_text_delta then
      callbacks.on_text_delta(delta)
    end
  end
end

---Pure parser for a single JSONL line or decoded table from `codex exec --json`.
---Verified against live `codex exec --json` output:
---  - `{"type":"thread.started","thread_id":"..."}`
---  - `{"type":"turn.started"}`
---  - `{"type":"item.started"|"item.updated"|"item.completed","item":{"id":"...","type":"agent_message"|"command_execution"|"mcp_tool_call"|"file_change"|"web_search"|"reasoning"|"error",...}}`
---  - `{"type":"turn.completed","usage":{...}}`
---  - `{"type":"error","message":"..."}`
---  - `{"type":"turn.failed","error":{"message":"..."}}`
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

  if type(obj) ~= "table" or type(obj.type) ~= "string" then
    return false
  end

  state.item_text = state.item_text or {}
  state.completed_messages = state.completed_messages or 0

  local ev = obj.type

  if ev == "thread.started" then
    if type(obj.thread_id) == "string" and obj.thread_id ~= "" then
      state.thread_id = obj.thread_id
      if callbacks.on_session_id then
        callbacks.on_session_id(obj.thread_id)
      end
    end
    return true
  end

  if ev == "turn.started" then
    state.last_error = nil
    return true
  end

  if (ev == "item.started" or ev == "item.updated" or ev == "item.completed") and type(obj.item) == "table" then
    local item = obj.item
    if item.type == "agent_message" then
      emit_agent_message_delta(state, item, callbacks)
      if ev == "item.completed" then
        state.completed_messages = state.completed_messages + 1
      end
      return true
    end

    if item.type == "error" and type(item.message) == "string" and item.message ~= "" then
      if state.last_error ~= item.message then
        state.last_error = item.message
        if callbacks.on_error then
          callbacks.on_error(item.message)
        end
      end
      return true
    end

    local tool_name, tool_detail = extract_tool_info(item, state.cwd)
    if tool_name and callbacks.on_tool_event then
      local status = (ev == "item.completed") and "done" or "running"
      if ev == "item.started" or ev == "item.completed" then
        callbacks.on_tool_event({
          status = status,
          name = tool_name,
          detail = tool_detail,
        })
      end
    end
    return true
  end

  if ev == "turn.completed" then
    state.turn_active = false
    state.turn_finished = true
    if callbacks.on_done then
      callbacks.on_done({
        thread_id = state.thread_id,
        usage = obj.usage,
      })
    end
    return true
  end

  if ev == "error" then
    local msg = obj.message or (type(obj.error) == "table" and obj.error.message) or "Codex error"
    state.turn_errored = true
    if state.last_error ~= msg then
      state.last_error = msg
      if callbacks.on_error then
        callbacks.on_error(msg)
      end
    end
    return true
  end

  if ev == "turn.failed" then
    local msg = (type(obj.error) == "table" and obj.error.message) or obj.message or "Codex turn failed"
    state.turn_active = false
    state.turn_finished = true
    state.turn_errored = true
    if state.last_error ~= msg then
      state.last_error = msg
      if callbacks.on_error then
        callbacks.on_error(msg)
      end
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
    thread_id = nil,
    turn_active = false,
    turn_finished = false,
    turn_errored = false,
    turn_emitted_text = false,
    item_text = {},
    completed_messages = 0,
    last_error = nil,
    closed = false,
    cancelling = false,
  }

  ---@type InstantMateProcessHandle?
  local proc = nil

  ---@type InstantMateAdapterSession
  local session = {}

  function session:send(prompt, callbacks)
    if state.closed then
      return
    end

    state.cancelling = false
    state.turn_active = true
    state.turn_finished = false
    state.turn_errored = false
    state.turn_emitted_text = false
    state.item_text = {}
    state.completed_messages = 0
    state.last_error = nil

    local stderr_lines = {}
    local cmd, args = M.build_command(opts, state.thread_id)

    local line_buf = base.create_line_buffer(function(line)
      if state.closed or state.cancelling then
        return
      end
      M.parse_event(line, state, callbacks)
    end)

    local spawned, err = base.spawn_process({
      cmd = cmd,
      args = args,
      cwd = opts.cwd,
      on_stdout = function(chunk)
        line_buf.push(chunk)
      end,
      on_stderr = function(chunk)
        for line in chunk:gmatch("[^\r\n]+") do
          if #stderr_lines < 20 then
            table.insert(stderr_lines, line)
          end
        end
      end,
      on_exit = function(code, _signal)
        line_buf.flush()
        proc = nil
        local was_cancelling = state.cancelling
        local already_finished = state.turn_finished
        local already_errored = state.turn_errored
        state.cancelling = false
        state.turn_active = false

        if state.closed or was_cancelling then
          return
        end

        if already_finished or already_errored then
          return
        end

        if code ~= 0 then
          local detail = #stderr_lines > 0 and table.concat(stderr_lines, "\n")
            or string.format("codex exited with code %d", code)
          if callbacks.on_error then
            callbacks.on_error(detail)
          end
        elseif callbacks.on_done then
          callbacks.on_done({ thread_id = state.thread_id })
        end
      end,
    })

    if not spawned then
      state.turn_active = false
      if callbacks.on_error then
        callbacks.on_error(err or "Failed to start codex")
      end
      return
    end

    proc = spawned
    proc:write(prompt)
    proc:shutdown_stdin()
  end

  function session:cancel()
    if state.closed or not state.turn_active then
      return
    end
    state.cancelling = true
    state.turn_active = false
    if proc then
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
    if proc then
      proc:terminate(500)
      proc = nil
    end
  end

  function session:update_config(new_agent_cfg)
    if state.closed then
      return
    end
    opts.agent_config = vim.deepcopy(new_agent_cfg or {})
  end

  function session:get_session_id()
    return state.thread_id
  end

  return session
end

return M
