# instant-mate.nvim

**English** | [한국어](README.ko.md)

A lightweight, **ephemeral, read-only AI Q&A side panel** for Neovim.

Open a right 1/3 native split while reading code, ask a quick question with your current file path and Visual selection automatically attached, follow up as needed, and close the panel to cleanly end the session and its background process.

> [!NOTE]
> **Current Support Status:** Reliable end-to-end operation is currently verified primarily with **Antigravity (`agy`)**. **Codex (`codex`)** is implemented as experimental and has limited live verification; other agents are not built-in yet.

```text
┌─────────────────── Editor (2/3) ───────────────────┬─ instant-mate [agy] · src/auth.ts:10-35 ── ⠋ ┐
│  10  async function refreshToken() {               │ ## You                                       │
│  11    // ...                                      │ > Context: `src/auth.ts:10-35`               │
│  ...                                               │                                              │
│  35  }                                             │ Can concurrent calls race here?              │
│                                                    │                                              │
│                                                    │ ## Antigravity                               │
│                                                    │ > ⚙ Read src/auth.ts                         │
│                                                    │                                              │
│                                                    │ Yes — there is no shared in-flight promise…  │
│                                                    ├─ Ask | CR:send  Tab:pane  C-c:stop  :q:close ┤
│                                                    │ Show a minimal promise deduplication fix█    │
└────────────────────────────────────────────────────┴──────────────────────────────────────────────┘
```

---

## Why `instant-mate.nvim`?

Most Neovim AI plugins aim to be full agentic IDEs — managing persistent chat histories, inline diffs, approval popups, `@` file pickers, or embedded `:terminal` TUIs.

`instant-mate.nvim` intentionally solves a smaller, sharper problem: **asking quick questions about code you are reading without breaking your Vim flow.**

- **Ephemeral by design** — no chat history database or stale sessions. Closing the panel terminates the agent process and wipes the buffers.
- **Read-only by default** — agents run in safe read-only modes (`agy --mode plan`, `codex exec -s read-only`) so you can explore code without unexpected edits.
- **Zero dependencies, zero bridges** — pure Neovim `>= 0.10` Lua APIs (`vim.uv`, native splits, `winbar`, built-in Markdown Treesitter). No `plenary.nvim`, `nui.nvim`, or external ACP bridge required.
- **Native reading UX** — not a PTY terminal wrapper:
  - `<Esc>` is **never remapped** (100% native Vim everywhere).
  - **No fighting auto-scroll** — only a newly submitted question scrolls to the top of the output pane; long streaming answers stay anchored so you read naturally from the start.
  - **Asymmetric safe close** — `q` closes immediately from the read-only output pane, while the editable input pane avoids single-key accidental closes (`:q`, `<C-w>q`, or global `<leader>iq` close both panes).

> **When to use something else:** If you want persistent agent sessions, inline code editing, diff approvals, or full TUI embedding, check out [`agentic.nvim`](https://github.com/carlos-algms/agentic.nvim), [`codecompanion.nvim`](https://github.com/olimorris/codecompanion.nvim), [`harnt.nvim`](https://github.com/PieterPel/harnt.nvim), or [`sidekick.nvim`](https://github.com/folke/sidekick.nvim).

---

## Features

- **Right 1/3 vertical split (`right_split`)** — keeps your code visible on the left and works natively with `<C-w>h/l/p` and window navigation plugins.
- **Live automatic editor context**:
  - Tracks your active file buffer, cursor line, and Visual selection in real time while the panel is open (updating the `winbar` automatically while ignoring floats and special buffers like Telescope or file trees).
  - Only sends updated context on a turn when your file, cursor line, or Visual selection actually changed — keeping follow-up questions lean.
  - Works seamlessly whether you press `<leader>im` from Visual mode or jump straight into the panel with `<C-w>l` / mouse click.
- **Multi-turn streaming** via official headless JSONL CLI interfaces:
  - **Antigravity (`agy`)** *(Verified)* — persistent NDJSON `stream-json` process with live tool indicators, sandboxed read-only shell commands, and session continuity.
  - **Codex (`codex`)** *(Experimental)* — `codex exec --json` + `codex exec resume --json` multi-turn support (implemented and unit-tested, but not yet thoroughly verified in live sessions).
  - **Extensible adapter registry** — register custom CLI adapters via `require("instant-mate.adapters").register(...)` (Claude Code adapter planned).
- **Unified Agent / Model / Effort popup (`gm` / `:InstantMateModel`)** — switch agents (`H/L`), pick per-agent models (`j/k`), and adjust reasoning effort (`h/l`) in one centered floating popup. Fetches live eligible models dynamically (`agy models` / `codex debug models`), switches models mid-session without losing history, switches agents while keeping previous output visible, and persists both your selected agent and per-agent model/effort across Neovim restarts via `stdpath("state")`.
- **Jump to `file:line` in editor (`gf` / `<CR>`)** — press `gf` or `<CR>` on any file reference in the output pane to jump directly to that file and line in your left editor window without closing the panel.
- **Browser Markdown & Mermaid preview (`go` / `:InstantMatePreview`)** — open the full session Q&A in your browser with rendered Markdown, tables, interactive zoomable Mermaid charts, dark/light toggle, and auto-scroll to your current turn (zero external dependencies via `vim.ui.open`).
- **One-key code block yank** — press `gy` inside any Markdown code fence in the output pane to copy it to the system clipboard (`+`).

---

## Requirements

- **Neovim `>= 0.10.0`**
- At least one supported coding agent CLI installed and authenticated locally:

| Agent | CLI | Status | Notes |
| :--- | :--- | :--- | :--- |
| **Antigravity** | [`agy`](https://antigravity.google) | **Verified (Primary)** | Actively tested end-to-end in live Neovim sessions |
| **Codex** | [`codex`](https://github.com/openai/codex) | **Experimental** | Adapter & unit tests implemented; limited live verification |
| **Claude Code** | `claude` | **Planned** | Not built-in yet; custom adapters supported via registry |

Verify your setup anytime with:

```vim
:checkhealth instant-mate
```

---

## Installation

### [`lazy.nvim`](https://github.com/folke/lazy.nvim)

```lua
{
  "toyseed/instant-mate.nvim", -- or use `dir = "/path/to/instant-mate.nvim"` for local dev
  cmd = { "InstantMate", "InstantMateSelect", "InstantMateModel", "InstantMatePreview", "InstantMateToggleNumber", "InstantMateClose" },
  keys = {
    { "<leader>im", mode = { "n", "x" }, desc = "InstantMate: Open / Focus / Attach" },
    { "<leader>iM", mode = { "n", "x" }, desc = "InstantMate: Select Agent" },
    { "<leader>iq", mode = "n", desc = "InstantMate: Close Session" },
  },
  opts = {},
}
```

### Quick Try Without Editing Your Config

```bash
nvim -c "set rtp+=/path/to/instant-mate.nvim" \
     -c "runtime plugin/instant-mate.lua" \
     -c "lua require('instant-mate').setup()" \
     README.md
```

---

## Usage & Keymaps

### Commands

| Command | Description |
| :--- | :--- |
| `:InstantMate [agent]` | Open panel (or smart-toggle focus / attach Visual selection if already open). Passing `[agent]` (`antigravity`, `codex`, `auto`) switches to and persists that default agent. |
| `:InstantMateSelect` | Choose from installed agents via `vim.ui.select`, switch/start a session, and persist the selected agent. |
| `:InstantMateModel [agent]` | Open the unified Agent / Model / Effort popup (`H/L` agent, `j/k` model, `h/l` effort, `<CR>` apply, `r` refresh). Persists selected agent and per-agent model/effort across Neovim restarts. |
| `:InstantMatePreview` | Open full rendered Markdown & Mermaid preview of the session in your browser. |
| `:InstantMateToggleNumber` | Toggle line numbers in the output pane. |
| `:InstantMateClose` | Close the panel and permanently terminate the session. |
| `:checkhealth instant-mate` | Check Neovim version and available agent CLIs. |

### Global Keymaps (Defaults)

| Mode | Key | Action |
| :--- | :--- | :--- |
| Normal / Visual | `<leader>im` | **Closed:** open panel · **In editor (Normal):** jump to input · **In editor (Visual):** attach selection to active session · **In panel:** return to editor |
| Normal / Visual | `<leader>iM` | Pick an agent (`:InstantMateSelect`) |
| Normal | `<leader>iq` | Close panel & end session from anywhere (including while focused in the editor) |

### Panel-Local Keymaps

| Pane / Mode | Key | Action |
| :--- | :--- | :--- |
| Input (Insert) | `<CR>` | Send prompt |
| Input (Insert) | `<S-CR>` / `<C-j>` | Insert newline |
| Output / Input (Normal) | `<Tab>` | Switch focus between Output and Input panes |
| Output (Normal) | `q` | Close panel & end session |
| Output / Input (Normal) | `:q` / `<C-w>q` / `<C-w>c` | Native split close (automatically closes sibling pane & ends session) |
| Output / Input (All, streaming) | `<C-c>` | Cancel in-flight response (keeps session; passes through when idle) |
| Output / Input (Normal) | `<C-w>h` / `<C-w>p` | Move focus back to editor (keeps session) |
| Output (Normal) | `i` / `a` | Jump to Input pane in Insert mode |
| Output (Normal) | `gy` | Yank Markdown code block under cursor to `+` register |
| Output (Normal) | `gf` / `gF` / `<CR>` | Jump to `file:line` or Markdown file link under cursor in editor window |
| Output / Input (Normal) | `gm` | Open unified Agent / Model / Effort selector popup |
| Output / Input (Normal) | `go` | Open full rendered Markdown & Mermaid preview in browser (`:InstantMatePreview`) |
| Output / Input (All) | `<Esc>` | **Unmapped** (100% native Vim) |

---

## Configuration

All options with their defaults:

```lua
require("instant-mate").setup({
  -- "auto" | "antigravity" | "codex"
  default_agent = "auto",
  agent_priority = { "antigravity", "claude", "codex" },

  -- "readonly" (recommended default) | "edit"
  permission_mode = "readonly",
  -- Persist popup model/effort selections to stdpath("state")/instant-mate/state.json
  persist_selection = true,
  state_file = nil,

  ui = {
    layout = "right_split",
    width = 0.33,       -- fraction (< 1) or fixed column count
    min_width = 48,
    input_height = 4,
    max_input_height = 10,
    show_tool_events = true,
    output_number = true, -- show line numbers in output pane (toggle with :InstantMateToggleNumber)
  },

  context = {
    always_include_filepath = true,
    include_selection = true,
    around_cursor_lines = 20,
    include_diagnostics = true,
    track_cursor = true, -- follow cursor, buffer switches, and Visual selection live
  },

  agents = {
    antigravity = {
      cmd = "agy",
      model = nil,
      effort = nil, -- "none" | "low" | "medium" | "high" | "xhigh" | "max"
      models = nil, -- optional fallback model list
      extra_args = {},
    },
    codex = {
      cmd = "codex",
      model = nil,
      effort = nil, -- "minimal" | "low" | "medium" | "high" | "xhigh"
      models = nil, -- optional custom model presets for the popup
      sandbox = "read-only",
      extra_args = {},
    },
    claude = {
      cmd = "claude",
      model = nil,
      effort = nil,
      models = nil,
      allowed_tools = { "Read", "Grep", "Glob" },
      extra_args = {},
    },
  },

  -- Set any keymap to `false` to disable
  keymaps = {
    toggle = "<leader>im",
    select_agent = "<leader>iM",
    select_model = false, -- optional global keymap (panel `gm` and `:InstantMateModel` always work)
    close = "<leader>iq",
  },
})
```

---

## Authentication & Terms of Service

`instant-mate.nvim` is strictly **auth-agnostic**:

- It never reads OAuth tokens, credential files, or keychains, and never calls vendor HTTP APIs directly.
- It only spawns the unmodified CLI binaries you installed locally over `stdio`, inheriting your existing shell environment (whether logged-in CLI sessions or API key environment variables).
- Usage and authentication remain governed by each CLI provider's Terms of Service.

---

## Development & Tests

Run the headless Neovim test suite:

```bash
nvim --headless -u NONE -l tests/run.lua
```

Detailed design notes live in [`docs/SPEC.md`](docs/SPEC.md).

## License

MIT
