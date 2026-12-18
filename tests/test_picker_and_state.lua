local T = _G.IMTest
local adapters = require("instant-mate.adapters")
local antigravity = require("instant-mate.adapters.antigravity")
local codex = require("instant-mate.adapters.codex")
local config = require("instant-mate.config")
local im = require("instant-mate")
local picker = require("instant-mate.picker")
local state_mod = require("instant-mate.state")

vim.cmd("runtime plugin/instant-mate.lua")

local function new_temp_state_file()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  return dir, dir .. "/state.json"
end

T.test("state.lua persists, reloads, clears, and survives corrupt JSON", function()
  local dir, path = new_temp_state_file()
  local cfg = { persist_selection = true, state_file = path }

  -- Missing file -> empty state
  local empty = state_mod.load(cfg)
  T.assert_eq(empty.agents, {})

  -- Save per-agent selections
  local ok1 = state_mod.set_agent_selection("antigravity", "gemini-4-neon-low", "low", cfg)
  T.assert_true(ok1, "saved antigravity selection")
  local ok2 = state_mod.set_agent_selection("codex", "o3", "medium", cfg)
  T.assert_true(ok2, "saved codex selection")

  local agy_sel = state_mod.get_agent_selection("antigravity", cfg)
  T.assert_eq(agy_sel.model, "gemini-4-neon-low")
  T.assert_eq(agy_sel.effort, "low")

  local codex_sel = state_mod.get_agent_selection("codex", cfg)
  T.assert_eq(codex_sel.model, "o3")
  T.assert_eq(codex_sel.effort, "medium")

  -- Clear resets to nil (Default CLI)
  state_mod.clear_agent_selection("antigravity", cfg)
  T.assert_eq(state_mod.get_agent_selection("antigravity", cfg), nil)
  T.assert_eq(state_mod.get_agent_selection("codex", cfg).model, "o3", "sibling agent preserved")

  -- Corrupt JSON falls back cleanly without throwing
  vim.fn.writefile({ "{not valid json" }, path)
  local fallback = state_mod.load(cfg)
  T.assert_eq(fallback.agents, {})

  -- persist_selection = false ignores file
  state_mod.set_agent_selection("codex", "gpt-5.4", "high", cfg)
  local disabled = state_mod.load({ persist_selection = false, state_file = path })
  T.assert_eq(disabled.agents, {})

  vim.fn.delete(dir, "rf")
end)

T.test("antigravity.parse_models_output strips spinner and groups effort variants", function()
  -- Test both TTY space-aligned output and piped TSV output
  local raw = table.concat({
    "\r⠋ Fetching available models...\r⠙ Fetching available models...\rgemini-4-neon-high            Gemini 4 Neon (High)",
    "gemini-4-neon-xhigh\tGemini 4 Neon (XHigh)",
    "gemini-4-neon-medium\tGemini 4 Neon (Medium)",
    "gemini-4-neon-low             Gemini 4 Neon (Low)",
    "gemini-pro-orchestrator-neon\tOrchestrator (Neon)",
    "claude-sonnet-5-5-high        Claude Sonnet 5.5 (High)",
    "claude-sonnet-5-5-low\tClaude Sonnet 5.5 (Low)",
  }, "\n")

  local items = antigravity.parse_models_output(raw)
  T.assert_eq(#items, 3, "grouped into 3 distinct model families")

  T.assert_eq(items[1].id, "gemini-4-neon")
  T.assert_eq(items[1].label, "Gemini 4 Neon")
  T.assert_eq(items[1].efforts, { "low", "medium", "high", "xhigh" })
  T.assert_eq(items[1].variants.low, "gemini-4-neon-low")
  T.assert_eq(items[1].variants.xhigh, "gemini-4-neon-xhigh")

  T.assert_eq(items[2].id, "gemini-pro-orchestrator-neon")
  T.assert_eq(items[2].label, "Orchestrator (Neon)")
  T.assert_eq(items[2].efforts, {})

  T.assert_eq(items[3].id, "claude-sonnet-5-5")
  T.assert_eq(items[3].efforts, { "low", "high" })
end)

T.test("codex.parse_models_catalog filters visibility, sorts by priority, and extracts efforts", function()
  local raw = vim.json.encode({
    models = {
      { slug = "codex-auto-review", display_name = "Codex Auto Review", visibility = "hide", priority = 1 },
      {
        slug = "gpt-5.5",
        display_name = "GPT-5.5",
        visibility = "list",
        priority = 14,
        supported_reasoning_levels = {
          { effort = "low" },
          { effort = "medium" },
          { effort = "high" },
        },
      },
      {
        slug = "gpt-6.3-astra",
        display_name = "GPT-6.3-Astra",
        visibility = "list",
        priority = 1,
        supported_reasoning_levels = {
          { effort = "low" },
          { effort = "medium" },
          { effort = "high" },
          { effort = "xhigh" },
          { effort = "max" },
          { effort = "ultra" },
          { effort = "persistent" },
        },
      },
    },
  })

  local items = codex.parse_models_catalog(raw)
  T.assert_eq(#items, 2)
  T.assert_eq(items[1].id, "gpt-6.3-astra")
  T.assert_eq(items[1].label, "GPT-6.3-Astra")
  T.assert_eq(items[1].efforts, { "default", "low", "medium", "high", "xhigh", "max", "ultra", "persistent" })
  T.assert_eq(items[2].id, "gpt-5.5")
  T.assert_eq(items[2].efforts, { "default", "low", "medium", "high" })
end)

T.test("antigravity and codex build_command handle model and effort flags cleanly", function()
  -- agy: effort-only (Default CLI + low)
  local _, agy_eff_only = antigravity.build_command({
    cwd = "/tmp",
    permission_mode = "readonly",
    agent_config = { cmd = "agy", model = nil, effort = "low" },
  })
  T.assert_true(vim.tbl_contains(agy_eff_only, "--effort"), "agy includes --effort when model is nil")
  T.assert_true(vim.tbl_contains(agy_eff_only, "low"))

  -- agy: variant model already encodes -low -> avoid redundant --effort flag
  local _, agy_variant = antigravity.build_command({
    cwd = "/tmp",
    permission_mode = "readonly",
    agent_config = { cmd = "agy", model = "gemini-4-neon-low", effort = "low" },
  })
  T.assert_true(vim.tbl_contains(agy_variant, "--model"))
  T.assert_true(vim.tbl_contains(agy_variant, "gemini-4-neon-low"))
  T.assert_false(vim.tbl_contains(agy_variant, "--effort"), "no redundant --effort when variant encodes it")

  -- agy: base/custom model + explicit effort -> pass both
  local _, agy_both = antigravity.build_command({
    cwd = "/tmp",
    permission_mode = "readonly",
    agent_config = { cmd = "agy", model = "custom-model", effort = "high" },
  })
  T.assert_true(vim.tbl_contains(agy_both, "--model"))
  T.assert_true(vim.tbl_contains(agy_both, "custom-model"))
  T.assert_true(vim.tbl_contains(agy_both, "--effort"))
  T.assert_true(vim.tbl_contains(agy_both, "high"))

  -- codex: turn 1 exec + turn 2 resume both include model_reasoning_effort
  local _, codex_t1 = codex.build_command({
    cwd = "/tmp",
    permission_mode = "readonly",
    agent_config = { cmd = "codex", model = "o3", effort = "low" },
  })
  T.assert_true(vim.tbl_contains(codex_t1, "-m"))
  T.assert_true(vim.tbl_contains(codex_t1, "o3"))
  T.assert_true(vim.tbl_contains(codex_t1, 'model_reasoning_effort="low"'))

  local _, codex_t2 = codex.build_command({
    cwd = "/tmp",
    permission_mode = "readonly",
    agent_config = { cmd = "codex", model = "o3", effort = "high" },
  }, "thread_abc")
  T.assert_true(vim.tbl_contains(codex_t2, "resume"))
  T.assert_true(vim.tbl_contains(codex_t2, 'model_reasoning_effort="high"'))
end)

T.test("picker popup selects model and effort, applies live mid-session, and persists across restart", function()
  im.close()
  vim.cmd("silent! only!")
  vim.cmd("enew!")
  vim.o.columns = 160
  vim.o.lines = 40

  local dir, state_path = new_temp_state_file()
  local updated_configs = {}
  local last_callbacks = nil

  local mock_adapter = {
    name = "mockpick",
    display_name = "MockPick",
    binary = "mockpick",
    default_efforts = { "default", "low", "medium", "high" },
    is_available = function()
      return true
    end,
    list_models = function(_cfg, cb)
      cb({
        {
          id = "alpha-model",
          label = "Alpha Model",
          efforts = { "low", "medium", "high" },
          variants = { low = "alpha-model-low", medium = "alpha-model-medium", high = "alpha-model-high" },
        },
        {
          id = "beta-fixed",
          label = "Beta Fixed",
          efforts = {},
          variants = {},
        },
      }, nil)
    end,
    create_session = function(opts)
      local sess_cfg = vim.deepcopy(opts.agent_config or {})
      return {
        send = function(_self, _prompt, callbacks)
          last_callbacks = callbacks
        end,
        cancel = function() end,
        close = function() end,
        update_config = function(_self, new_cfg)
          sess_cfg = vim.deepcopy(new_cfg)
          table.insert(updated_configs, vim.deepcopy(new_cfg))
        end,
        get_config = function()
          return sess_cfg
        end,
      }
    end,
  }

  adapters.register(mock_adapter)
  im.setup({
    default_agent = "mockpick",
    persist_selection = true,
    state_file = state_path,
  })

  -- Command registered
  local cmds = vim.api.nvim_get_commands({})
  T.assert_true(cmds.InstantMateModel ~= nil, ":InstantMateModel registered")

  -- Open session and verify initial winbar
  local sess = im.toggle()
  T.assert_match(vim.wo[sess.ui.output_win].winbar, "instant%-mate %[mockpick%]")

  -- Trigger picker via `gm` from panel (Normal mode)
  vim.cmd("stopinsert")
  vim.api.nvim_set_current_win(sess.ui.output_win)
  local gm_maps = vim.api.nvim_buf_get_keymap(sess.ui.output_buf, "n")
  local found_gm = false
  for _, m in ipairs(gm_maps) do
    if m.lhs == "gm" then
      found_gm = true
      break
    end
  end
  T.assert_true(found_gm, "gm keymap bound in output pane")

  local handle = im.select_model()
  T.assert_true(handle ~= nil and vim.api.nvim_win_is_valid(handle.win), "floating picker opened")

  -- Move down to Alpha Model (idx 2; default effort picks medium), then `h` -> low, then <CR>
  local cr = vim.api.nvim_replace_termcodes("<CR>", true, false, true)
  vim.api.nvim_feedkeys("jh" .. cr, "tx", false)

  T.assert_false(vim.api.nvim_win_is_valid(handle.win), "picker closed after confirm")
  T.assert_eq(#updated_configs, 1, "live adapter session received update_config")
  T.assert_eq(updated_configs[1].model, "alpha-model-low")
  T.assert_eq(updated_configs[1].effort, "low")
  T.assert_match(vim.wo[sess.ui.output_win].winbar, "mockpick:alpha%-model/low")

  -- Streaming guard: cannot switch while streaming
  sess:submit("hello")
  T.assert_eq(sess:set_model_effort("beta-fixed", nil), false, "blocked while streaming")
  last_callbacks.on_done()

  -- Close session and simulate Neovim restart (config.reset + im.setup)
  im.close()
  config.reset()
  im.setup({
    default_agent = "mockpick",
    persist_selection = true,
    state_file = state_path,
  })

  local restored_cfg = config.get().agents.mockpick
  T.assert_eq(restored_cfg.model, "alpha-model-low", "model persisted across restart")
  T.assert_eq(restored_cfg.effort, "low", "effort persisted across restart")

  -- Reopen session -> immediately uses persisted model & effort
  local sess2 = im.toggle()
  T.assert_match(vim.wo[sess2.ui.output_win].winbar, "mockpick:alpha%-model/low")

  -- Test cancel with <Esc> does not mutate selection
  local handle2 = im.select_model()
  T.assert_true(handle2 ~= nil and vim.api.nvim_win_is_valid(handle2.win))
  local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
  vim.api.nvim_feedkeys("j" .. esc, "tx", false)
  T.assert_false(vim.api.nvim_win_is_valid(handle2.win), "picker closed on <Esc>")
  T.assert_eq(sess2.agent_config.model, "alpha-model-low", "selection unchanged after cancel")

  im.close()
  adapters.reset_defaults()
  vim.fn.delete(dir, "rf")
end)

T.test("unified picker switches agents with H/L, keeps per-agent models, preserves output buffer, and persists selected_agent", function()
  im.close()
  vim.cmd("silent! only!")
  vim.cmd("enew!")
  vim.o.columns = 160
  vim.o.lines = 40

  local dir, state_path = new_temp_state_file()
  local stats = {
    a_closed = 0,
    a_sent = {},
    b_closed = 0,
    b_sent = {},
    last_cb = nil,
  }

  local function make_agent(name, display, models, sent_tbl, close_key)
    return {
      name = name,
      display_name = display,
      binary = name,
      default_efforts = { "default", "low", "medium", "high" },
      is_available = function()
        return true
      end,
      list_models = function(_cfg, cb)
        cb(models, nil)
      end,
      create_session = function(_opts)
        return {
          send = function(_self, prompt, callbacks)
            table.insert(sent_tbl, prompt)
            stats.last_cb = callbacks
          end,
          cancel = function() end,
          close = function()
            stats[close_key] = stats[close_key] + 1
          end,
          update_config = function() end,
        }
      end,
    }
  end

  local mock_a = make_agent("mock_a", "AgentA", {
    { id = "a-fast", label = "A Fast", efforts = { "low", "high" }, variants = {} },
  }, stats.a_sent, "a_closed")

  local mock_b = make_agent("mock_b", "AgentB", {
    { id = "b-deep", label = "B Deep", efforts = { "medium", "high" }, variants = {} },
  }, stats.b_sent, "b_closed")

  adapters.register(mock_a)
  adapters.register(mock_b)

  im.setup({
    default_agent = "auto",
    agent_priority = { "mock_a", "mock_b" },
    persist_selection = true,
    state_file = state_path,
  })

  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "local x = 42", "return x" })
  local sess = im.toggle()
  T.assert_eq(sess.adapter.name, "mock_a")

  -- Turn 1 on mock_a
  sess:submit("question for A")
  stats.last_cb.on_text_delta("answer from A")
  stats.last_cb.on_done()

  -- Open picker, select model "a-fast" + effort "low" for mock_a, confirm
  local h1 = im.select_model()
  T.assert_true(h1 ~= nil and vim.api.nvim_win_is_valid(h1.win))
  local cr = vim.api.nvim_replace_termcodes("<CR>", true, false, true)
  vim.api.nvim_feedkeys("j" .. cr, "tx", false) -- a-fast defaults to low (first effort since medium absent)
  T.assert_eq(sess.adapter.name, "mock_a")
  T.assert_eq(sess.agent_config.model, "a-fast")
  T.assert_eq(sess.agent_config.effort, "low")

  -- Open picker again, press L to switch to mock_b, pick b-deep + high (j then l then CR)
  local h2 = im.select_model()
  T.assert_true(h2 ~= nil and vim.api.nvim_win_is_valid(h2.win))
  vim.api.nvim_feedkeys("Ljl" .. cr, "tx", false)

  T.assert_eq(stats.a_closed, 1, "previous agent A session closed cleanly")
  T.assert_eq(sess.adapter.name, "mock_b", "active session switched to mock_b")
  T.assert_eq(sess.agent_config.model, "b-deep")
  T.assert_eq(sess.agent_config.effort, "high")
  T.assert_match(vim.wo[sess.ui.output_win].winbar, "mock_b:b%-deep/high")

  -- Output buffer preserves previous agent A answer AND appends switch notice
  local out_text = table.concat(vim.api.nvim_buf_get_lines(sess.ui.output_buf, 0, -1, false), "\n")
  T.assert_match(out_text, "answer from A", "previous conversation preserved")
  T.assert_match(out_text, "Switched agent to AgentB:b%-deep/high %(new session%)")

  -- First turn on newly switched agent B receives [Editor Context]
  sess:submit("second opinion from B")
  T.assert_eq(#stats.b_sent, 1)
  T.assert_match(stats.b_sent[1], "%[Editor Context%]")
  T.assert_match(stats.b_sent[1], "second opinion from B")
  stats.last_cb.on_done()

  -- Simulate Neovim restart: both selected_agent (mock_b) and BOTH agents' models persist!
  im.close()
  config.reset()
  im.setup({
    default_agent = "auto",
    agent_priority = { "mock_a", "mock_b" },
    persist_selection = true,
    state_file = state_path,
  })

  T.assert_eq(config.get().default_agent, "mock_b", "selected_agent persisted across restart")
  T.assert_eq(config.get().agents.mock_a.model, "a-fast", "mock_a model independently preserved")
  T.assert_eq(config.get().agents.mock_a.effort, "low", "mock_a effort independently preserved")
  T.assert_eq(config.get().agents.mock_b.model, "b-deep", "mock_b model preserved")
  T.assert_eq(config.get().agents.mock_b.effort, "high", "mock_b effort preserved")

  -- Opening with no arg immediately launches persisted mock_b
  local sess_restarted = im.toggle()
  T.assert_eq(sess_restarted.adapter.name, "mock_b")

  -- Explicit :InstantMate mock_a switches live session AND persists mock_a as new default!
  vim.cmd("stopinsert")
  vim.cmd("InstantMate mock_a")
  T.assert_eq(sess_restarted.adapter.name, "mock_a")
  T.assert_eq(sess_restarted.agent_config.model, "a-fast", "restored mock_a saved model on switch")
  T.assert_eq(state_mod.get_selected_agent(config.get()), "mock_a", ":InstantMate <agent> persisted default")

  -- If persisted agent becomes unavailable on next startup, fallback cleanly to auto priority
  im.close()
  adapters.unregister("mock_a")
  config.reset()
  im.setup({
    default_agent = "auto",
    agent_priority = { "mock_b" },
    persist_selection = true,
    state_file = state_path,
  })
  T.assert_eq(config.get().default_agent, "auto", "unavailable persisted agent falls back safely")

  adapters.reset_defaults()
  vim.fn.delete(dir, "rf")
end)
