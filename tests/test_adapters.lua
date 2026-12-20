local T = _G.IMTest
local adapters = require("instant-mate.adapters")
local antigravity = require("instant-mate.adapters.antigravity")
local base = require("instant-mate.adapters.base")
local codex = require("instant-mate.adapters.codex")
local config = require("instant-mate.config")

T.test("base.create_line_buffer handles split chunks, CRLF, and flush", function()
  local lines = {}
  local lb = base.create_line_buffer(function(l)
    table.insert(lines, l)
  end)

  lb.push('{"a":1}\r\n{"b":')
  lb.push('2}\n\n{"c":3}')
  T.assert_eq(lines, { '{"a":1}', '{"b":2}' })
  lb.flush()
  T.assert_eq(lines, { '{"a":1}', '{"b":2}', '{"c":3}' })
end)

T.test("base.spawn_process streams stdout and terminates cleanly", function()
  local output = ""
  local exited = false
  local proc, err = base.spawn_process({
    cmd = "/bin/sh",
    args = { "-c", "printf 'hello-stream\\n'; sleep 10" },
    on_stdout = function(chunk)
      output = output .. chunk
    end,
    on_exit = function()
      exited = true
    end,
  })
  T.assert_true(proc ~= nil, err or "spawn failed")

  local got_out = vim.wait(2000, function()
    return output:find("hello-stream", 1, true) ~= nil
  end, 20)
  T.assert_true(got_out, "received stdout chunk")

  proc:terminate(300)
  local did_exit = vim.wait(2000, function()
    return exited
  end, 20)
  T.assert_true(did_exit, "process terminated")
  T.assert_false(proc:is_alive())
end)

T.test("antigravity.build_command enforces readonly plan mode and -p '' ordering", function()
  local cmd, args = antigravity.build_command({
    cwd = "/repo",
    permission_mode = "readonly",
    agent_config = { cmd = "agy", model = "gemini-pro", extra_args = { "--effort", "low" } },
  }, "conv-123")

  T.assert_eq(cmd, "agy")
  T.assert_eq(args, {
    "--input-format",
    "stream-json",
    "--output-format",
    "stream-json",
    "--mode",
    "plan",
    "--resume",
    "conv-123",
    "--model",
    "gemini-pro",
    "--effort",
    "low",
    "-p",
    "",
  })

  local _, edit_args = antigravity.build_command({
    cwd = "/repo",
    permission_mode = "edit",
    agent_config = { cmd = "agy" },
  })
  T.assert_eq(edit_args[6], "accept-edits")

  local encoded = antigravity.encode_input("hello")
  local decoded = vim.json.decode(vim.trim(encoded))
  T.assert_eq(decoded, {
    event = "user",
    message = { role = "user", content = "hello" },
  })
end)

T.test("antigravity.parse_event parses real agy stream-json events accurately", function()
  local state = { cwd = "/repo" }
  local deltas = {}
  local tools = {}
  local session_ids = {}
  local done_meta = nil
  local errors = {}

  local cb = {
    on_text_delta = function(d)
      table.insert(deltas, d)
    end,
    on_tool_event = function(ev)
      table.insert(tools, ev)
    end,
    on_session_id = function(id)
      table.insert(session_ids, id)
    end,
    on_done = function(meta)
      done_meta = meta
    end,
    on_error = function(e)
      table.insert(errors, e)
    end,
  }

  local real_lines = {
    '{"event":"init","conversation_id":"e94f7938-2e67-42d4-bf4c-8a26311c3f6c","init":{"cwd":"/repo","permission_mode":"request-review"}}',
    '{"event":"step_update","step_update":{"conversation_id":"e94f7938-2e67-42d4-bf4c-8a26311c3f6c","step_index":0,"state":"DONE","step_type":"user_input"}}',
    '{"event":"step_update","step_update":{"conversation_id":"e94f7938-2e67-42d4-bf4c-8a26311c3f6c","step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"Checking "}}',
    '{"event":"step_update","step_update":{"conversation_id":"e94f7938-2e67-42d4-bf4c-8a26311c3f6c","step_index":1,"state":"DONE","step_type":"agent_response","text_delta":"file.\\n"}}',
    '{"event":"step_update","step_update":{"conversation_id":"e94f7938-2e67-42d4-bf4c-8a26311c3f6c","step_index":2,"state":"ACTIVE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"/repo/.gitignore"}}}}',
    '{"event":"step_update","step_update":{"conversation_id":"e94f7938-2e67-42d4-bf4c-8a26311c3f6c","step_index":2,"state":"DONE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"/repo/.gitignore"},"output":"13 lines"}}}',
    '{"event":"step_update","step_update":{"conversation_id":"e94f7938-2e67-42d4-bf4c-8a26311c3f6c","step_index":3,"state":"ACTIVE","step_type":"agent_response","text_delta":"Done!"}}',
    '{"event":"result","result":{"conversation_id":"e94f7938-2e67-42d4-bf4c-8a26311c3f6c","status":"SUCCESS","response":"Checking file.\\nDone!","num_turns":1}}',
  }

  for _, line in ipairs(real_lines) do
    T.assert_true(antigravity.parse_event(line, state, cb), "handled line")
  end

  T.assert_eq(state.conversation_id, "e94f7938-2e67-42d4-bf4c-8a26311c3f6c")
  T.assert_eq(session_ids, { "e94f7938-2e67-42d4-bf4c-8a26311c3f6c" })
  T.assert_eq(table.concat(deltas), "Checking file.\nDone!")
  T.assert_eq(tools, {
    { status = "running", name = "read_file", detail = ".gitignore" },
    { status = "done", name = "read_file", detail = ".gitignore" },
  })
  T.assert_eq(#errors, 0)
  T.assert_true(done_meta ~= nil)
  T.assert_eq(done_meta.num_turns, 1)

  -- Error result handling
  local err_line = '{"event":"result","result":{"conversation_id":"e94f7938-2e67-42d4-bf4c-8a26311c3f6c","status":"ERROR","error":"bad input"}}'
  antigravity.parse_event(err_line, state, cb)
  T.assert_eq(errors, { "bad input" })
end)

T.test("codex.build_command builds turn 1 exec and turn 2 resume commands", function()
  local cmd1, args1 = codex.build_command({
    cwd = "/repo",
    permission_mode = "readonly",
    agent_config = { cmd = "codex", sandbox = "read-only", model = "o3" },
  }, nil)
  T.assert_eq(cmd1, "codex")
  T.assert_eq(args1, {
    "exec",
    "--json",
    "--skip-git-repo-check",
    "-s",
    "read-only",
    "-C",
    "/repo",
    "-c",
    'approval_policy="never"',
    "-m",
    "o3",
    "-",
  })

  local cmd2, args2 = codex.build_command({
    cwd = "/repo",
    permission_mode = "readonly",
    agent_config = { cmd = "codex", sandbox = "read-only" },
  }, "01a284fe-47d4-7a61-ac7c-6b4c42353ecb")
  T.assert_eq(cmd2, "codex")
  T.assert_eq(args2, {
    "exec",
    "resume",
    "--json",
    "--skip-git-repo-check",
    "-c",
    'sandbox_mode="read-only"',
    "-c",
    'approval_policy="never"',
    "01a284fe-47d4-7a61-ac7c-6b4c42353ecb",
    "-",
  })
end)

T.test("codex.parse_event parses thread, tools, incremental text, completion, and deduplicated errors", function()
  local state = { cwd = "/repo" }
  local deltas = {}
  local tools = {}
  local session_ids = {}
  local done_meta = nil
  local errors = {}

  local cb = {
    on_text_delta = function(d)
      table.insert(deltas, d)
    end,
    on_tool_event = function(ev)
      table.insert(tools, ev)
    end,
    on_session_id = function(id)
      table.insert(session_ids, id)
    end,
    on_done = function(meta)
      done_meta = meta
    end,
    on_error = function(e)
      table.insert(errors, e)
    end,
  }

  local stream = {
    '{"type":"thread.started","thread_id":"01a284fe-47d4-7a61-ac7c-6b4c42353ecb"}',
    '{"type":"turn.started"}',
    '{"type":"item.started","item":{"id":"cmd_1","type":"command_execution","command":"rg foo src/"}}',
    '{"type":"item.completed","item":{"id":"cmd_1","type":"command_execution","command":"rg foo src/"}}',
    '{"type":"item.started","item":{"id":"msg_1","type":"agent_message","text":"Hello"}}',
    '{"type":"item.updated","item":{"id":"msg_1","type":"agent_message","text":"Hello world"}}',
    '{"type":"item.completed","item":{"id":"msg_1","type":"agent_message","text":"Hello world!"}}',
    '{"type":"turn.completed","usage":{"input_tokens":100,"output_tokens":20}}',
  }

  for _, line in ipairs(stream) do
    T.assert_true(codex.parse_event(line, state, cb))
  end

  T.assert_eq(session_ids, { "01a284fe-47d4-7a61-ac7c-6b4c42353ecb" })
  T.assert_eq(deltas, { "Hello", " world", "!" })
  T.assert_eq(tools, {
    { status = "running", name = "shell", detail = "rg foo src/" },
    { status = "done", name = "shell", detail = "rg foo src/" },
  })
  T.assert_true(done_meta ~= nil)
  T.assert_eq(done_meta.thread_id, "01a284fe-47d4-7a61-ac7c-6b4c42353ecb")
  T.assert_eq(#errors, 0)

  -- Verify error + turn.failed deduplication (observed in live codex 401 output)
  local err_state = { cwd = "/repo" }
  codex.parse_event('{"type":"error","message":"Token expired"}', err_state, cb)
  codex.parse_event('{"type":"turn.failed","error":{"message":"Token expired"}}', err_state, cb)
  T.assert_eq(errors, { "Token expired" })
end)

T.test("adapters registry supports priority resolution and extensible registration (claude-ready)", function()
  adapters.reset_defaults()
  config.reset()

  adapters.register({
    name = "claude",
    display_name = "Claude",
    binary = "claude",
    is_available = function()
      return true
    end,
    create_session = function()
      return {
        send = function() end,
        cancel = function() end,
        close = function() end,
      }
    end,
  })

  local cfg = config.setup({
    default_agent = "auto",
    agent_priority = { "claude", "antigravity", "codex" },
  })
  local resolved, err = adapters.resolve(nil, cfg)
  T.assert_true(resolved ~= nil, err)
  T.assert_eq(resolved.name, "claude")

  adapters.reset_defaults()
  config.reset()
end)
