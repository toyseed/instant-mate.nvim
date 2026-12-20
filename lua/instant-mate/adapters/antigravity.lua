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

local EFFORT_ORDER = {
  default = 0,
  none = 1,
  low = 2,
  medium = 3,
  high = 4,
  xhigh = 5,
  max = 6,
}

M.default_efforts = { "default", "none", "low", "medium", "high", "xhigh", "max" }

---Read-only shell command prefix rules passed via `agy --settings` in readonly mode
---so headless `--mode plan` can run inspection commands without interactive prompts.
M.readonly_allowed_commands = {
  "command(find)",
  "command(rg)",
  "command(grep)",
  "command(ls)",
  "command(fd)",
  "command(tree)",
  "command(cat)",
  "command(head)",
  "command(tail)",
  "command(wc)",
  "command(file)",
  "command(stat)",
  "command(pwd)",
  "command(git status)",
  "command(git diff)",
  "command(git log)",
  "command(git show)",
  "command(git branch)",
  "command(git rev-parse)",
  "command(git ls-files)",
  "command(git blame)",
}

local TERMINAL_TOOL_STATES = {
  DONE = true,
  ERROR = true,
  FAILED = true,
  CANCELED = true,
  CANCELLED = true,
}

---@type table<string, InstantMateModelItem[]>
local models_cache = {}

function M.clear_models_cache()
  models_cache = {}
end

---@param model? string
---@param effort? string
---@return boolean
local function model_encodes_effort(model, effort)
  if type(model) ~= "string" or type(effort) ~= "string" or effort == "" then
    return false
  end
  local suffix = "-" .. effort:lower()
  return model:lower():sub(-#suffix) == suffix
end

---@param effort_list string[]
local function sort_efforts(effort_list)
  table.sort(effort_list, function(a, b)
    local oa = EFFORT_ORDER[a:lower()] or 99
    local ob = EFFORT_ORDER[b:lower()] or 99
    if oa ~= ob then
      return oa < ob
    end
    return a < b
  end)
end

---@param raw string
---@return InstantMateModelItem[]
function M.parse_models_output(raw)
  if type(raw) ~= "string" or raw == "" then
    return {}
  end

  local groups = {}
  local order = {}

  for line in raw:gmatch("[^\n]+") do
    -- Strip terminal carriage-return spinner frames and ANSI escape codes
    local cleaned = line:match(".*\r(.*)$") or line
    cleaned = cleaned:gsub("\27%[[0-9;]*[A-Za-z]", "")
    cleaned = vim.trim(cleaned)
    -- Non-TTY piped `agy models` uses single-tab separation; TTY uses 2+ spaces.
    local id, label = cleaned:match("^([%w%._%-]+)\t+(.+)$")
    if not id then
      id, label = cleaned:match("^([%w%._%-]+)%s%s+(.+)$")
    end
    if id and label then
      label = vim.trim(label)
      local base_id, eff = id:match("^(.+)%-([%a]+)$")
      local eff_lower = eff and eff:lower() or nil
      if base_id and eff_lower and EFFORT_ORDER[eff_lower] and eff_lower ~= "default" then
        local base_label = label:gsub("%s*%([%a]+%)%s*$", "")
        base_label = vim.trim(base_label)
        if base_label == "" then
          base_label = base_id
        end

        local grp = groups[base_id]
        if not grp then
          grp = {
            id = base_id,
            label = base_label,
            efforts = {},
            variants = {},
          }
          groups[base_id] = grp
          table.insert(order, base_id)
        end
        if not grp.variants[eff_lower] then
          grp.variants[eff_lower] = id
          table.insert(grp.efforts, eff_lower)
        end
      else
        if not groups[id] then
          groups[id] = {
            id = id,
            label = label,
            efforts = {},
            variants = {},
          }
          table.insert(order, id)
        end
      end
    end
  end

  local result = {}
  for _, key in ipairs(order) do
    local grp = groups[key]
    if #grp.efforts > 0 then
      sort_efforts(grp.efforts)
    end
    table.insert(result, grp)
  end
  return result
end

---@param configured? (string|table)[]
---@return InstantMateModelItem[]
local function normalize_configured_models(configured)
  if type(configured) ~= "table" or #configured == 0 then
    return {}
  end
  local out = {}
  for _, item in ipairs(configured) do
    if type(item) == "string" and item ~= "" then
      table.insert(out, {
        id = item,
        label = item,
        efforts = vim.deepcopy(M.default_efforts),
        variants = {},
      })
    elseif type(item) == "table" and type(item.id) == "string" and item.id ~= "" then
      table.insert(out, {
        id = item.id,
        label = item.label or item.id,
        efforts = item.efforts or vim.deepcopy(M.default_efforts),
        variants = item.variants or {},
      })
    end
  end
  return out
end

---Asynchronously fetch available models from `agy models` (cached per Neovim session).
---@param agent_cfg? InstantMateAgentConfig
---@param callback fun(items: InstantMateModelItem[], err?: string)
---@param opts? { force_refresh?: boolean, cwd?: string }
function M.list_models(agent_cfg, callback, opts)
  opts = opts or {}
  local cmd = (agent_cfg and agent_cfg.cmd) or M.binary

  if not opts.force_refresh and models_cache[cmd] and #models_cache[cmd] > 0 then
    callback(vim.deepcopy(models_cache[cmd]), nil)
    return
  end

  local fallback = normalize_configured_models(agent_cfg and agent_cfg.models)
  local ok_exec = base.is_executable(cmd)
  if not ok_exec then
    callback(fallback, string.format("'%s' is not executable", cmd))
    return
  end

  local ok_sys, sys_err = pcall(vim.system, { cmd, "models" }, {
    text = true,
    cwd = opts.cwd or vim.fn.getcwd(),
  }, vim.schedule_wrap(function(res)
    local parsed = M.parse_models_output((res and res.stdout) or "")
    if #parsed > 0 then
      models_cache[cmd] = parsed
      callback(vim.deepcopy(parsed), nil)
    elseif #fallback > 0 then
      callback(fallback, nil)
    else
      local msg = vim.trim((res and res.stderr) or "")
      if msg == "" then
        msg = string.format("agy models returned no models (exit %d)", (res and res.code) or -1)
      end
      callback({}, msg)
    end
  end))

  if not ok_sys then
    callback(fallback, tostring(sys_err))
  end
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

  if opts.permission_mode ~= "edit" then
    table.insert(args, "--sandbox")
    local allow = type(agent_cfg.readonly_commands) == "table" and agent_cfg.readonly_commands
      or M.readonly_allowed_commands
    if #allow > 0 then
      table.insert(args, "--settings")
      table.insert(args, vim.json.encode({
        permissions = {
          allow = allow,
        },
      }))
    end
  end

  if resume_id and resume_id ~= "" then
    table.insert(args, "--resume")
    table.insert(args, resume_id)
  end

  if agent_cfg.model and agent_cfg.model ~= "" then
    table.insert(args, "--model")
    table.insert(args, agent_cfg.model)
  end

  if agent_cfg.effort and agent_cfg.effort ~= "" and agent_cfg.effort ~= "default" then
    if not model_encodes_effort(agent_cfg.model, agent_cfg.effort) then
      table.insert(args, "--effort")
      table.insert(args, agent_cfg.effort)
    end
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

---@param tool_info? table
---@return string?
local function extract_tool_error(tool_info)
  if type(tool_info) ~= "table" or tool_info.error == nil then
    return nil
  end
  if type(tool_info.error) == "table" then
    if type(tool_info.error.message) == "string" and tool_info.error.message ~= "" then
      return tool_info.error.message
    end
  elseif type(tool_info.error) == "string" and tool_info.error ~= "" then
    return tool_info.error
  end
  return nil
end

---@param denied_actions table
---@return string
local function format_denied_actions(denied_actions)
  local names = {}
  for _, item in ipairs(denied_actions) do
    if type(item) == "table" then
      local display = type(item.display_name) == "string" and item.display_name ~= "" and item.display_name or nil
      local action = type(item.action) == "string" and item.action ~= "" and item.action or nil
      if display and action and display ~= action then
        table.insert(names, string.format("%s (%s)", display, action))
      elseif display or action then
        table.insert(names, display or action)
      end
    elseif type(item) == "string" and item ~= "" then
      table.insert(names, item)
    end
  end
  return #names > 0 and table.concat(names, ", ") or "unknown"
end

---Pure parser for a single NDJSON line or decoded table from `agy --output-format stream-json`.
---Verified against live `agy` CLI output:
---  - `{"event":"init","conversation_id":"...","init":{...}}`
---  - `{"event":"step_update","step_update":{"conversation_id":"...","step_index":N,"state":"ACTIVE"|"DONE"|"ERROR"|"CANCELED","step_type":"user_input"|"agent_response"|"tool","text_delta":"...","tool_name":"...","tool_info":{...}}}`
---  - `{"event":"result","result":{"conversation_id":"...","status":"SUCCESS"|"ERROR","response":"...","error":"...","denied_actions":[...],"num_turns":N,"usage":{...}}}`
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
      local is_terminal = TERMINAL_TOOL_STATES[su.state] == true
      local status = is_terminal and "done" or "running"
      local detail = extract_tool_detail(su.tool_info, state.cwd)

      local tool_err = extract_tool_error(su.tool_info)
      if tool_err then
        state.last_tool_error = tool_err
      end

      local should_emit = true
      if status == "running" and su.step_index ~= nil then
        state.seen_tool_steps = state.seen_tool_steps or {}
        if state.seen_tool_steps[su.step_index] then
          should_emit = false
        else
          state.seen_tool_steps[su.step_index] = true
        end
      end

      if should_emit and callbacks.on_tool_event then
        local tool_ev = {
          status = status,
          name = name,
          detail = detail,
        }
        if is_terminal and su.state ~= "DONE" then
          tool_ev.ok = false
        end
        callbacks.on_tool_event(tool_ev)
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

    if not state.turn_emitted_text then
      if type(res.denied_actions) == "table" and #res.denied_actions > 0 then
        local msg = string.format(
          "Antigravity produced no response because tool permission was denied: %s",
          format_denied_actions(res.denied_actions)
        )
        if state.last_tool_error and state.last_tool_error ~= "" then
          msg = msg .. " (" .. state.last_tool_error .. ")"
        end
        state.turn_active = false
        if callbacks.on_error then
          callbacks.on_error(msg)
        end
        return true
      elseif state.last_tool_error and state.last_tool_error ~= "" then
        state.turn_active = false
        if callbacks.on_error then
          callbacks.on_error("Antigravity produced no response after tool error: " .. state.last_tool_error)
        end
        return true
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
    last_tool_error = nil,
    seen_tool_steps = {},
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
    state.last_tool_error = nil
    state.seen_tool_steps = {}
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

  function session:update_config(new_agent_cfg)
    if state.closed then
      return
    end
    opts.agent_config = vim.deepcopy(new_agent_cfg or {})
    -- Terminate idle persistent process so next send() respawns with --resume <conversation_id>
    -- and the newly selected model/effort flags.
    if proc and not state.turn_active then
      state.cancelling = true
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
