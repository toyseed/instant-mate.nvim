local T = _G.IMTest
local adapters = require("instant-mate.adapters")
local config = require("instant-mate.config")
local im = require("instant-mate")
local ui_mod = require("instant-mate.ui")

-- Ensure plugin commands are loaded
vim.cmd("runtime plugin/instant-mate.lua")

local function make_mock_adapter()
  local calls = {
    sent = {},
    cancelled = 0,
    closed = 0,
    last_callbacks = nil,
  }

  local adapter = {
    name = "mock",
    display_name = "MockAgent",
    binary = "mock-cli",
    is_available = function()
      return true
    end,
    create_session = function(_opts)
      return {
        send = function(_self, prompt, callbacks)
          table.insert(calls.sent, prompt)
          calls.last_callbacks = callbacks
        end,
        cancel = function(_self)
          calls.cancelled = calls.cancelled + 1
        end,
        close = function(_self)
          calls.closed = calls.closed + 1
        end,
      }
    end,
  }

  return adapter, calls
end

local function reset_editor()
  im.close()
  vim.cmd("silent! only!")
  vim.cmd("enew!")
  vim.o.columns = 160
  vim.o.lines = 40
end

local function has_buf_keymap(buf, mode, lhs)
  local maps = vim.api.nvim_buf_get_keymap(buf, mode)
  for _, m in ipairs(maps) do
    if m.lhs == lhs then
      return true
    end
  end
  return false
end

T.test("plugin/instant-mate.lua registers user commands", function()
  local cmds = vim.api.nvim_get_commands({})
  T.assert_true(cmds.InstantMate ~= nil, ":InstantMate registered")
  T.assert_true(cmds.InstantMateSelect ~= nil, ":InstantMateSelect registered")
  T.assert_true(cmds.InstantMatePreview ~= nil, ":InstantMatePreview registered")
  T.assert_true(cmds.InstantMateToggleNumber ~= nil, ":InstantMateToggleNumber registered")
  T.assert_true(cmds.InstantMateClose ~= nil, ":InstantMateClose registered")
end)

T.test("right_split 2-pane UI layout, options, winbar, auto-resize, and VimResized", function()
  reset_editor()
  local mock, _ = make_mock_adapter()
  adapters.register(mock)
  im.setup({ default_agent = "mock" })

  local editor_win = vim.api.nvim_get_current_win()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "line 1", "line 2", "line 3" })

  local sess = im.toggle()
  T.assert_true(sess ~= nil, "session opened")
  T.assert_eq(sess.state, "idle")

  local out_win = sess.ui.output_win
  local in_win = sess.ui.input_win
  local out_buf = sess.ui.output_buf
  local in_buf = sess.ui.input_buf

  T.assert_true(vim.api.nvim_win_is_valid(out_win), "output win valid")
  T.assert_true(vim.api.nvim_win_is_valid(in_win), "input win valid")
  T.assert_eq(vim.api.nvim_get_current_win(), in_win, "focus starts in input pane")

  -- Right split geometry: output_win is to the right of editor_win, input_win is below output_win
  local ed_pos = vim.api.nvim_win_get_position(editor_win)
  local out_pos = vim.api.nvim_win_get_position(out_win)
  local in_pos = vim.api.nvim_win_get_position(in_win)
  T.assert_true(out_pos[2] > ed_pos[2], "panel is to the right of editor")
  T.assert_eq(out_pos[2], in_pos[2], "input and output share same right column")
  T.assert_true(in_pos[1] > out_pos[1], "input is below output")

  -- Width is 1/3 of 160 = 52 (>= min_width 48)
  local expected_w = ui_mod.calc_width(config.get().ui)
  T.assert_eq(expected_w, 52)
  T.assert_eq(vim.api.nvim_win_get_width(out_win), 52)

  -- Buffer/window options
  T.assert_eq(vim.bo[out_buf].filetype, "instant-mate-output")
  T.assert_eq(vim.bo[out_buf].buftype, "nofile")
  T.assert_eq(vim.bo[out_buf].bufhidden, "hide")
  T.assert_eq(vim.bo[out_buf].modifiable, false)
  T.assert_eq(vim.wo[out_win].winfixwidth, true)
  T.assert_eq(vim.wo[out_win].wrap, true)
  if vim.fn.exists("+winfixbuf") == 1 then
    T.assert_eq(vim.wo[out_win].winfixbuf, true)
    T.assert_eq(vim.wo[in_win].winfixbuf, true)
  end
  T.assert_eq(vim.bo[in_buf].buftype, "nofile")
  T.assert_eq(vim.bo[in_buf].modifiable, true)
  T.assert_eq(vim.api.nvim_win_get_height(in_win), 4)

  -- Winbar headers
  T.assert_match(vim.wo[out_win].winbar, "instant%-mate %[mock%-cli%]")
  T.assert_match(vim.wo[in_win].winbar, "Ask")

  -- Input height auto-expands up to max_input_height (10)
  vim.api.nvim_buf_set_lines(in_buf, 0, -1, false, { "1", "2", "3", "4", "5", "6", "7" })
  sess.ui:resize_input()
  T.assert_eq(vim.api.nvim_win_get_height(in_win), 7)
  vim.api.nvim_buf_set_lines(in_buf, 0, -1, false, { "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12" })
  sess.ui:resize_input()
  T.assert_eq(vim.api.nvim_win_get_height(in_win), 10)

  -- VimResized preserves 1/3 width
  vim.o.columns = 180
  vim.api.nvim_exec_autocmds("VimResized", {})
  T.assert_eq(vim.api.nvim_win_get_width(out_win), 59)

  im.close()
  adapters.reset_defaults()
end)

T.test("Option A keymaps: no <Esc>, asymmetric q, i/a jump, Tab switch, gy code block yank, <C-c> streaming-only", function()
  reset_editor()
  local mock, calls = make_mock_adapter()
  adapters.register(mock)
  im.setup({ default_agent = "mock" })

  local sess = im.toggle()
  local out_buf = sess.ui.output_buf
  local in_buf = sess.ui.input_buf
  local out_win = sess.ui.output_win
  local in_win = sess.ui.input_win

  -- NEVER map <Esc> in either pane!
  for _, mode in ipairs({ "n", "i", "x", "v" }) do
    T.assert_false(has_buf_keymap(out_buf, mode, "<Esc>"), "output must not map <Esc> in " .. mode)
    T.assert_false(has_buf_keymap(in_buf, mode, "<Esc>"), "input must not map <Esc> in " .. mode)
  end

  -- Asymmetric q: mapped in Output Normal, NOT mapped in Input Normal
  T.assert_true(has_buf_keymap(out_buf, "n", "q"), "output maps q")
  T.assert_false(has_buf_keymap(in_buf, "n", "q"), "input must NOT map q")

  -- <Tab> switches panes
  vim.cmd("stopinsert")
  vim.api.nvim_set_current_win(in_win)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Tab>", true, false, true), "mx", false)
  T.assert_eq(vim.api.nvim_get_current_win(), out_win, "Tab moved input -> output")
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Tab>", true, false, true), "mx", false)
  T.assert_eq(vim.api.nvim_get_current_win(), in_win, "Tab moved output -> input")

  -- Output Normal `i` jumps to Input pane
  vim.api.nvim_set_current_win(out_win)
  vim.api.nvim_feedkeys("i", "mx", false)
  T.assert_eq(vim.api.nvim_get_current_win(), in_win, "Output i jumped to input")
  vim.cmd("stopinsert")

  -- Output Normal `gy` yanks markdown code block under cursor
  sess:submit("show code")
  calls.last_callbacks.on_text_delta("Here is code:\n```lua\nlocal x = 42\nprint(x)\n```\nDone.")
  calls.last_callbacks.on_done()

  vim.api.nvim_set_current_win(out_win)
  local out_lines = vim.api.nvim_buf_get_lines(out_buf, 0, -1, false)
  local code_line_idx = nil
  for i, l in ipairs(out_lines) do
    if l == "local x = 42" then
      code_line_idx = i
      break
    end
  end
  T.assert_true(code_line_idx ~= nil, "found code line")
  vim.api.nvim_win_set_cursor(out_win, { code_line_idx, 0 })
  local yanked = sess.ui:yank_code_block()
  T.assert_eq(yanked, "local x = 42\nprint(x)")
  T.assert_eq(vim.fn.getreg('"'), "local x = 42\nprint(x)")

  -- <C-c> when idle does NOT cancel
  T.assert_eq(sess.state, "idle")
  local ctrl_c_maps = vim.api.nvim_buf_get_keymap(in_buf, "n")
  local ctrl_c_map = nil
  for _, m in ipairs(ctrl_c_maps) do
    if m.lhs == "<C-C>" or m.lhs == "<C-c>" then
      ctrl_c_map = m
      break
    end
  end
  T.assert_true(ctrl_c_map ~= nil and ctrl_c_map.callback ~= nil, "<C-c> mapping present")
  local idle_ret = ctrl_c_map.callback()
  T.assert_eq(idle_ret, "\3", "<C-c> passes through raw Ctrl-C when idle")
  T.assert_eq(calls.cancelled, 0)

  -- <C-c> while streaming cancels and keeps session open
  sess:submit("second question")
  T.assert_eq(sess.state, "streaming")
  local stream_ret = ctrl_c_map.callback()
  T.assert_eq(stream_ret, "", "<C-c> intercepts while streaming")
  vim.wait(200, function()
    return sess.state == "idle"
  end, 10)
  T.assert_eq(sess.state, "idle")
  T.assert_eq(calls.cancelled, 1)
  T.assert_true(sess:is_open(), "session stays open after cancel")

  -- Output Normal `q` closes panel & ends session
  vim.api.nvim_set_current_win(out_win)
  vim.api.nvim_feedkeys("q", "mx", false)
  T.assert_eq(im.get_session(), nil)
  T.assert_eq(calls.closed, 1)
  T.assert_false(vim.api.nvim_win_is_valid(out_win))
  T.assert_false(vim.api.nvim_win_is_valid(in_win))

  adapters.reset_defaults()
end)

T.test("WinClosed closes sibling pane and terminates session for both Output and Input panes", function()
  reset_editor()
  local mock, calls = make_mock_adapter()
  adapters.register(mock)
  im.setup({ default_agent = "mock" })

  local editor_win = vim.api.nvim_get_current_win()

  -- Case 1: :q on Input pane
  local sess1 = im.toggle()
  local out_win1 = sess1.ui.output_win
  local in_win1 = sess1.ui.input_win
  vim.cmd("stopinsert")
  vim.api.nvim_set_current_win(in_win1)
  vim.cmd("q")

  T.assert_eq(im.get_session(), nil, "session cleared after :q on input")
  T.assert_false(vim.api.nvim_win_is_valid(out_win1), "sibling output pane closed")
  T.assert_eq(calls.closed, 1)
  T.assert_eq(vim.api.nvim_get_current_win(), editor_win, "focus returned to editor")

  -- Case 2: :q on Output pane
  local sess2 = im.toggle()
  local out_win2 = sess2.ui.output_win
  local in_win2 = sess2.ui.input_win
  vim.cmd("stopinsert")
  vim.api.nvim_set_current_win(out_win2)
  vim.cmd("q")

  T.assert_eq(im.get_session(), nil, "session cleared after :q on output")
  T.assert_false(vim.api.nvim_win_is_valid(in_win2), "sibling input pane closed")
  T.assert_eq(calls.closed, 2)
  T.assert_eq(vim.api.nvim_get_current_win(), editor_win, "focus returned to editor")

  adapters.reset_defaults()
end)

T.test("smart toggle, follow-up Visual context attach, streaming lifecycle, and :InstantMateClose from editor", function()
  reset_editor()
  local mock, calls = make_mock_adapter()
  adapters.register(mock)
  im.setup({ default_agent = "mock" })

  local editor_win = vim.api.nvim_get_current_win()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, {
    "local a = 1",
    "local b = 2",
    "local c = 3",
    "return a + b + c",
  })

  -- 1. Open from Editor -> focuses Input
  local sess = im.toggle()
  T.assert_eq(vim.api.nvim_get_current_win(), sess.ui.input_win)

  -- Turn 1 sends [Editor Context]
  sess:submit("What does this do?")
  T.assert_match(calls.sent[1], "%[Editor Context%]")
  T.assert_match(calls.sent[1], "What does this do%?")

  -- Tool running -> streaming -> done transitions
  calls.last_callbacks.on_tool_event({ status = "running", name = "read_file", detail = "foo.lua" })
  T.assert_eq(sess.state, "tool_running")
  calls.last_callbacks.on_tool_event({ status = "done", name = "read_file", detail = "foo.lua" })
  T.assert_eq(sess.state, "streaming")
  calls.last_callbacks.on_text_delta("It adds three numbers.")
  calls.last_callbacks.on_done()
  T.assert_eq(sess.state, "idle")

  -- Turn 2 without new Visual attach does NOT re-send context
  sess:submit("Any edge cases?")
  T.assert_eq(calls.sent[2], "Any edge cases?")
  calls.last_callbacks.on_text_delta("None.")
  calls.last_callbacks.on_done()

  -- 2. Toggle while focused in Panel -> returns to Editor (session stays open!)
  vim.cmd("stopinsert")
  im.toggle()
  T.assert_eq(vim.api.nvim_get_current_win(), editor_win)
  T.assert_true(sess:is_open())

  -- 3. Toggle while in Editor (Normal) -> returns to existing Input pane
  im.toggle()
  T.assert_eq(vim.api.nvim_get_current_win(), sess.ui.input_win)

  -- 4. Go back to Editor, attach Visual selection via :2,3InstantMate -> attaches to EXISTING session
  vim.cmd("stopinsert")
  im.toggle()
  T.assert_eq(vim.api.nvim_get_current_win(), editor_win)
  vim.cmd("2,3InstantMate")
  T.assert_eq(im.get_session(), sess, "same session reused on visual attach")
  T.assert_eq(vim.api.nvim_get_current_win(), sess.ui.input_win)
  T.assert_match(vim.wo[sess.ui.output_win].winbar, ":2%-3")

  -- Turn 3 includes [Additional Editor Context] with lines 2-3
  sess:submit("What about these two lines?")
  T.assert_match(calls.sent[3], "%[Additional Editor Context%]")
  T.assert_match(calls.sent[3], "%- Selected Lines: 2%-3")
  T.assert_match(calls.sent[3], "local b = 2\nlocal c = 3")
  calls.last_callbacks.on_done()

  -- 5. Close from Editor via :InstantMateClose
  vim.cmd("stopinsert")
  im.toggle()
  T.assert_eq(vim.api.nvim_get_current_win(), editor_win)
  vim.cmd("InstantMateClose")
  T.assert_eq(im.get_session(), nil)
  T.assert_eq(calls.closed, 1)

  adapters.reset_defaults()
end)

T.test("InstantMateSelect selects agent via vim.ui.select and opens session", function()
  reset_editor()
  local mock, _ = make_mock_adapter()
  adapters.register(mock)
  im.setup({ default_agent = "auto", agent_priority = { "mock" }, persist_selection = false })

  local orig_select = vim.ui.select
  vim.ui.select = function(items, _opts, on_choice)
    on_choice(items[1])
  end

  local ok, err = pcall(function()
    vim.cmd("InstantMateSelect")
    local sess = im.get_session()
    T.assert_true(sess ~= nil, "session opened via select")
    T.assert_eq(sess.adapter.name, "mock")
  end)

  vim.ui.select = orig_select
  im.close()
  adapters.reset_defaults()

  if not ok then
    error(err)
  end
end)

T.test("new question scrolls to top of output viewport without auto-scrolling during streaming", function()
  reset_editor()
  local mock, calls = make_mock_adapter()
  adapters.register(mock)
  im.setup({ default_agent = "mock" })

  local sess = im.toggle()
  local out_win = sess.ui.output_win
  local out_buf = sess.ui.output_buf

  local function get_topline()
    return vim.api.nvim_win_call(out_win, function()
      return vim.fn.winsaveview().topline
    end)
  end

  -- Turn 1: question pinned to top; long streaming response does NOT auto-scroll
  sess:submit("first question")
  T.assert_eq(get_topline(), 1, "turn 1 starts at top line 1")
  T.assert_eq(vim.api.nvim_win_get_cursor(out_win)[1], 1, "turn 1 cursor at line 1")

  local many = {}
  for i = 1, 60 do
    table.insert(many, "answer line " .. tostring(i))
  end
  calls.last_callbacks.on_text_delta(table.concat(many, "\n"))
  T.assert_eq(get_topline(), 1, "streaming does not move topline")
  T.assert_eq(vim.api.nvim_win_get_cursor(out_win)[1], 1, "streaming does not move cursor")
  calls.last_callbacks.on_done()

  -- Turn 2: new question snaps to top of output viewport
  local before_turn2 = vim.api.nvim_buf_line_count(out_buf)
  sess:submit("second question")
  local turn2_top = get_topline()
  T.assert_true(turn2_top > before_turn2, "turn 2 question scrolled to top of viewport")
  T.assert_eq(
    vim.api.nvim_buf_get_lines(out_buf, turn2_top - 1, turn2_top, false)[1],
    "## You",
    "topline is the new ## You header"
  )

  -- Streaming turn 2 keeps viewport anchored at turn 2 question
  calls.last_callbacks.on_text_delta(table.concat(many, "\n"))
  T.assert_eq(get_topline(), turn2_top, "turn 2 streaming does not auto-scroll away from question")

  calls.last_callbacks.on_done()
  im.close()
  adapters.reset_defaults()
end)

T.test("winbar formatting adapts to narrow widths without left-clipping labels", function()
  local in_48 = ui_mod.format_input_winbar(48, "<leader>iq")
  T.assert_true(vim.fn.strdisplaywidth(in_48) <= 48, "input winbar fits within 48 cols")
  T.assert_match(in_48, "^ Ask ")

  local in_36 = ui_mod.format_input_winbar(36, "<leader>iq")
  T.assert_true(vim.fn.strdisplaywidth(in_36) <= 36, "input winbar fits within 36 cols")
  T.assert_match(in_36, "^ Ask ")

  local in_70 = ui_mod.format_input_winbar(70, "<leader>iq")
  T.assert_true(vim.fn.strdisplaywidth(in_70) <= 70, "input winbar fits within 70 cols")
  T.assert_match(in_70, "<leader>iq/:q:close")

  local out_50 = ui_mod.format_output_winbar(
    50,
    "agy",
    "very/deeply/nested/directory/path/auth_token_service.lua:10-35",
    "⠋ Thinking..."
  )
  T.assert_match(out_50, "^ instant%-mate %[agy%]")
  T.assert_match(out_50, "…")
  T.assert_match(out_50, "10%-35")
  T.assert_match(out_50, "Thinking%.%.%.")
end)

T.test("live context tracks editor cursor, buffer switch, direct Visual jump, and ignores floats/special bufs", function()
  reset_editor()
  local mock, calls = make_mock_adapter()
  adapters.register(mock)
  im.setup({ default_agent = "mock" })

  local tmpdir = vim.fn.tempname()
  vim.fn.mkdir(tmpdir, "p")
  local file_a = tmpdir .. "/alpha.lua"
  local file_b = tmpdir .. "/beta.lua"
  vim.fn.writefile({ "local a1 = 1", "local a2 = 2", "local a3 = 3", "local a4 = 4", "local a5 = 5" }, file_a)
  vim.fn.writefile({ "local b1 = 10", "local b2 = 20", "local b3 = 30" }, file_b)

  vim.cmd("edit " .. vim.fn.fnameescape(file_a))
  local editor_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_cursor(editor_win, { 1, 0 })

  local sess = im.toggle()
  local out_win = sess.ui.output_win
  T.assert_match(vim.wo[out_win].winbar, "alpha%.lua:1")

  -- Turn 1 on alpha.lua:1
  sess:submit("turn 1")
  T.assert_match(calls.sent[1], "%[Editor Context%]")
  T.assert_match(calls.sent[1], "%- Cursor Line: 1")
  calls.last_callbacks.on_done()

  -- Move cursor in alpha.lua from line 1 to line 4 -> winbar updates live
  vim.cmd("stopinsert")
  vim.api.nvim_set_current_win(editor_win)
  vim.api.nvim_win_set_cursor(editor_win, { 4, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_win_get_buf(editor_win) })
  T.assert_match(vim.wo[out_win].winbar, "alpha%.lua:4")

  -- Return to panel and submit -> automatically sends updated cursor context
  vim.api.nvim_set_current_win(sess.ui.input_win)
  sess:submit("turn 2 after cursor move")
  T.assert_match(calls.sent[2], "%[Additional Editor Context%]")
  T.assert_match(calls.sent[2], "%- Cursor Line: 4")
  calls.last_callbacks.on_done()

  -- Bounce to editor without moving line 4, then back -> no duplicate context sent
  vim.api.nvim_set_current_win(editor_win)
  vim.api.nvim_set_current_win(sess.ui.input_win)
  sess:submit("turn 3 same position")
  T.assert_eq(calls.sent[3], "turn 3 same position")
  calls.last_callbacks.on_done()

  -- Switch to beta.lua line 2 -> winbar updates & next turn sends beta.lua:2
  vim.api.nvim_set_current_win(editor_win)
  vim.cmd("edit " .. vim.fn.fnameescape(file_b))
  vim.api.nvim_win_set_cursor(editor_win, { 2, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_win_get_buf(editor_win) })
  T.assert_match(vim.wo[out_win].winbar, "beta%.lua:2")

  -- Opening a floating nofile popup must NOT clobber tracked context
  local float_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[float_buf].buftype = "nofile"
  local float_win = vim.api.nvim_open_win(float_buf, true, {
    relative = "editor",
    width = 20,
    height = 5,
    row = 1,
    col = 1,
  })
  T.assert_match(vim.wo[out_win].winbar, "beta%.lua:2", "float window ignored by live context tracker")
  vim.api.nvim_win_close(float_win, true)

  vim.api.nvim_set_current_win(sess.ui.input_win)
  sess:submit("turn 4 on beta")
  T.assert_match(calls.sent[4], "%[Additional Editor Context%]")
  T.assert_match(calls.sent[4], "beta%.lua")
  T.assert_match(calls.sent[4], "%- Cursor Line: 2")
  calls.last_callbacks.on_done()

  -- Select lines 1-3 in Visual Line mode on beta.lua and jump straight to panel (WinLeave)
  vim.api.nvim_set_current_win(editor_win)
  vim.api.nvim_win_set_cursor(editor_win, { 1, 0 })
  vim.cmd("normal! V2j")
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_win_get_buf(editor_win) })
  T.assert_match(vim.wo[out_win].winbar, "beta%.lua:1%-3")

  vim.api.nvim_set_current_win(sess.ui.input_win)
  vim.cmd("normal! " .. vim.api.nvim_replace_termcodes("<Esc>", true, false, true))
  sess:submit("turn 5 visual jump")
  T.assert_match(calls.sent[5], "%[Additional Editor Context%]")
  T.assert_match(calls.sent[5], "%- Selected Lines: 1%-3")
  T.assert_match(calls.sent[5], "local b1 = 10")
  T.assert_match(calls.sent[5], "local b3 = 30")
  calls.last_callbacks.on_done()

  -- Follow-up while staying in panel must NOT re-send cursor context
  sess:submit("turn 6 stay in panel")
  T.assert_eq(calls.sent[6], "turn 6 stay in panel")
  calls.last_callbacks.on_done()

  im.close()
  adapters.reset_defaults()
  vim.fn.delete(tmpdir, "rf")
end)

T.test("Output pane gf and <CR> jump to referenced file:line in editor window", function()
  reset_editor()
  local mock, calls = make_mock_adapter()
  adapters.register(mock)
  im.setup({ default_agent = "mock", persist_selection = false })

  local tmpdir = vim.fn.tempname()
  vim.fn.mkdir(tmpdir .. "/.git", "p")
  vim.fn.mkdir(tmpdir .. "/src", "p")
  local file_a = tmpdir .. "/src/first.lua"
  local file_b = tmpdir .. "/src/second.lua"
  vim.fn.writefile({ "line 1", "line 2", "line 3" }, file_a)
  vim.fn.writefile({ "b1", "b2", "b3", "b4", "b5", "b6" }, file_b)

  local uv = vim.uv or vim.loop
  local real_b = uv.fs_realpath(file_b) or file_b

  -- Pure extraction tests
  local loc1 = ui_mod.extract_file_location("Check `src/second.lua:4` for details.", 10, tmpdir)
  T.assert_true(loc1 ~= nil)
  T.assert_eq(loc1.path, real_b)
  T.assert_eq(loc1.line, 4)

  local loc_md = ui_mod.extract_file_location("See [second](file://" .. file_b .. "#L5-L6)", 5, tmpdir)
  T.assert_true(loc_md ~= nil)
  T.assert_eq(loc_md.path, real_b)
  T.assert_eq(loc_md.line, 5)

  local doc_md = tmpdir .. "/guide.md"
  vim.fn.writefile({ "# Overview", "hello" }, doc_md)
  local real_doc = uv.fs_realpath(doc_md) or doc_md
  local loc_anchor = ui_mod.extract_file_location("Read [Guide](guide.md#overview) for context.", 6, tmpdir)
  T.assert_true(loc_anchor ~= nil)
  T.assert_eq(loc_anchor.path, real_doc)
  T.assert_eq(loc_anchor.line, nil)

  local loc_url = ui_mod.extract_file_location("Visit https://example.com:8080/foo.lua:10", 10, tmpdir)
  T.assert_eq(loc_url, nil, "ignores http/https URLs")

  -- Live jump test via Output pane gf / gF / <CR>
  vim.cmd("edit " .. vim.fn.fnameescape(file_a))
  local editor_win = vim.api.nvim_get_current_win()
  local sess = im.toggle()
  T.assert_true(has_buf_keymap(sess.ui.output_buf, "n", "gf"), "gf bound in output")
  T.assert_true(has_buf_keymap(sess.ui.output_buf, "n", "gF"), "gF bound in output")

  sess:submit("Where is b5?")
  calls.last_callbacks.on_text_delta("Look at `src/second.lua:5` right here.")
  calls.last_callbacks.on_done()

  vim.cmd("stopinsert")
  vim.api.nvim_set_current_win(sess.ui.output_win)
  -- Find the line containing `src/second.lua:5`
  local out_lines = vim.api.nvim_buf_get_lines(sess.ui.output_buf, 0, -1, false)
  local target_lnum = nil
  for i, l in ipairs(out_lines) do
    if l:find("src/second.lua:5", 1, true) then
      target_lnum = i
      break
    end
  end
  T.assert_true(target_lnum ~= nil, "found reference line in output buffer")
  vim.api.nvim_win_set_cursor(sess.ui.output_win, { target_lnum, 0 })

  local jumped = sess.ui:jump_to_file_under_cursor()
  T.assert_true(jumped, "jumped to file reference")
  T.assert_eq(vim.api.nvim_get_current_win(), editor_win, "reused origin editor window")
  local jumped_path = uv.fs_realpath(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(editor_win)))
  T.assert_eq(jumped_path, real_b, "opened src/second.lua in editor")
  T.assert_eq(vim.api.nvim_win_get_cursor(editor_win)[1], 5, "moved cursor to line 5")
  T.assert_true(sess:is_open(), "panel stays open after jumping")

  -- Output pane buffer protection: :edit inside output_win is blocked by winfixbuf,
  -- and even a forced nvim_win_set_buf redirects the foreign buffer to editor_win and keeps responses working!
  vim.api.nvim_set_current_win(sess.ui.output_win)
  if vim.fn.exists("+winfixbuf") == 1 then
    local ok_edit = pcall(vim.cmd, "edit " .. vim.fn.fnameescape(doc_md))
    T.assert_false(ok_edit, ":edit inside output_win blocked by winfixbuf")
    T.assert_eq(vim.api.nvim_win_get_buf(sess.ui.output_win), sess.ui.output_buf)
  end

  -- Simulate an external plugin bypassing winfixbuf via low-level nvim_win_set_buf
  local foreign_buf = vim.fn.bufadd(doc_md)
  vim.fn.bufload(foreign_buf)
  if vim.fn.exists("+winfixbuf") == 1 then
    vim.wo[sess.ui.output_win].winfixbuf = false
  end
  vim.api.nvim_win_set_buf(sess.ui.output_win, foreign_buf)
  vim.api.nvim_exec_autocmds("BufWinEnter", { buffer = foreign_buf })

  T.assert_eq(vim.api.nvim_win_get_buf(sess.ui.output_win), sess.ui.output_buf, "output_win restored to output_buf")
  T.assert_true(vim.api.nvim_buf_is_valid(sess.ui.output_buf), "output_buf survived hijack attempt")
  T.assert_eq(vim.api.nvim_win_get_buf(editor_win), foreign_buf, "foreign markdown buffer redirected to editor_win")

  -- Follow-up turn still renders properly in output_buf!
  sess:submit("Still working?")
  calls.last_callbacks.on_text_delta("Yes, still alive!")
  calls.last_callbacks.on_done()
  local after_text = table.concat(vim.api.nvim_buf_get_lines(sess.ui.output_buf, 0, -1, false), "\n")
  T.assert_match(after_text, "Yes, still alive!")

  im.close()
  adapters.reset_defaults()
  vim.fn.delete(tmpdir, "rf")
end)

T.test("Output pane shows line numbers by default and toggles via :InstantMateToggleNumber", function()
  reset_editor()
  local mock_adapter = make_mock_adapter()
  adapters.register(mock_adapter)
  im.setup({
    default_agent = "mock",
    persist_selection = false,
  })

  local editor_win = vim.api.nvim_get_current_win()
  vim.go.relativenumber = false
  vim.wo[editor_win].relativenumber = true

  local sess = im.toggle()
  local out_win = sess.ui.output_win
  local in_win = sess.ui.input_win

  -- Visible by default even while focused in input_win (no focus-dependent toggling)
  T.assert_eq(vim.api.nvim_get_current_win(), in_win)
  T.assert_eq(vim.wo[out_win].number, true, "line numbers shown by default")
  T.assert_eq(vim.wo[out_win].relativenumber, true, "mirrors editor relativenumber")

  -- Moving focus between output_win and editor_win keeps line numbers unchanged
  vim.api.nvim_set_current_win(out_win)
  T.assert_eq(vim.wo[out_win].number, true)
  vim.api.nvim_set_current_win(editor_win)
  T.assert_eq(vim.wo[out_win].number, true, "stays visible when unfocused")

  -- Command toggles line numbers off
  vim.cmd("InstantMateToggleNumber")
  T.assert_eq(vim.wo[out_win].number, false, "toggled off by command")
  T.assert_eq(vim.wo[out_win].relativenumber, false)

  -- Toggled preference persists when reopening panel in same Neovim session
  im.close()
  local sess2 = im.toggle()
  T.assert_eq(vim.wo[sess2.ui.output_win].number, false, "stays off after reopen")

  -- Command toggles line numbers back on
  vim.wo[editor_win].relativenumber = false
  vim.cmd("InstantMateToggleNumber")
  T.assert_eq(vim.wo[sess2.ui.output_win].number, true, "toggled back on by command")
  T.assert_eq(vim.wo[sess2.ui.output_win].relativenumber, false)

  im.close()
  adapters.reset_defaults()
end)
