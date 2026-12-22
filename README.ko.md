# instant-mate.nvim

[English](README.md) | **한국어**

Neovim용 경량 **일회성(Ephemeral) · 읽기 전용 AI Q&A 사이드 패널** 플러그인입니다.

코드를 읽다가 우측 1/3 네이티브 분할 패널을 열어 현재 파일 경로와 Visual 선택 영역이 자동 첨부된 상태로 가볍게 질문하고, 꼬리 질문을 이어간 뒤, 패널을 닫으면 세션과 백그라운드 프로세스가 깔끔하게 종료됩니다.

> [!NOTE]
> **현재 지원 상태:** 현재 정상 동작은 주로 **Antigravity (`agy`)** 환경 기준으로 검증되어 있습니다. **Codex (`codex`)** 어댑터는 실험적(Experimental) 구현 상태로 실환경 검증이 제한적이며, 그 외 에이전트는 아직 내장되어 있지 않습니다.

```text
┌─────────────────── Editor (2/3) ───────────────────┬─ instant-mate [agy] · src/auth.ts:10-35 ── ⠋ ┐
│  10  async function refreshToken() {               │ ## You                                       │
│  11    // ...                                      │ > Context: `src/auth.ts:10-35`               │
│  ...                                               │                                              │
│  35  }                                             │ 이 함수에서 동시 요청 시 race condition 있어? │
│                                                    │                                              │
│                                                    │ ## Antigravity                               │
│                                                    │ > ⚙ Read src/auth.ts                         │
│                                                    │                                              │
│                                                    │ 네, 공유 중인 in-flight Promise가 없어서…    │
│                                                    ├─ Ask | CR:send  Tab:pane  C-c:stop  :q:close ┤
│                                                    │ promise deduplication 예시 간단히 보여줘█     │
└────────────────────────────────────────────────────┴──────────────────────────────────────────────┘
```

---

## 왜 `instant-mate.nvim`인가요?

대부분의 Neovim AI 플러그인은 영구 채팅 기록, 인라인 코드 수정, Diff 승인, `@` 파일 픽커, `:terminal` TUI 임베딩 등 **풀 에이전틱 IDE**를 지향합니다.

`instant-mate.nvim`은 의도적으로 더 작고 선명한 문제 하나에만 집중합니다. **코드를 읽는 흐름을 끊지 않고, 가볍게 묻고 답만 본 뒤 끝내는 것**입니다.

- **일회성(Ephemeral) 설계** — 채팅 히스토리 DB나 방치된 세션이 남지 않습니다. 패널을 닫으면 에이전트 프로세스를 종료하고 버퍼를 즉시 정리합니다.
- **기본 읽기 전용(Read-Only)** — `agy --mode plan`, `codex exec -s read-only` 등 안전한 읽기 전용 모드로 실행되어 의도치 않은 코드 수정 없이 탐색에 집중할 수 있습니다.
- **외부 의존성·브리지 없음** — `plenary.nvim`, `nui.nvim`, 외부 npm ACP 브리지 없이 순수 Neovim `>= 0.10` 내장 API(`vim.uv`, 네이티브 분할, `winbar`, 내장 Markdown Treesitter)만으로 동작합니다.
- **네이티브 Neovim 읽기 UX** — PTY 터미널 래퍼가 아닌 순수 Neovim 버퍼 경험을 제공합니다.
  - **`<Esc>` 100% 순정 유지** — `<Esc>`를 절대 가로채지 않아 습관적 연타로 세션이 닫히는 사고가 없습니다.
  - **방해하지 않는 스크롤** — 새 질문을 보낼 때만 해당 질문(`## You`)이 응답 창 맨 위로 이동하며, 긴 답변이 스트리밍되는 동안 자동 스크롤하지 않아 처음부터 편하게 읽을 수 있습니다.
  - **비대칭 안전 닫기** — 읽기 전용 응답창에서는 `q`로 즉각 종료하고, 편집 가능한 입력창에서는 단일 키 오타 종료를 막아두었습니다(`:q`, `<C-w>q`, 글로벌 `<leader>iq`로 두 창 동시 종료).

> **다른 플러그인이 더 잘 맞는 경우:** 영구 세션, 인라인 코드 편집, Diff 승인, 전체 TUI 임베딩이 필요하시다면 [`agentic.nvim`](https://github.com/carlos-algms/agentic.nvim), [`codecompanion.nvim`](https://github.com/olimorris/codecompanion.nvim), [`harnt.nvim`](https://github.com/PieterPel/harnt.nvim), [`sidekick.nvim`](https://github.com/folke/sidekick.nvim)을 추천합니다.

---

## 주요 기능

- **우측 1/3 수직 분할 (`right_split`)** — 원본 코드를 가리지 않으며 `<C-w>h/l/p` 및 기존 윈도우 이동 플러그인과 그대로 호환됩니다.
- **실시간 에디터 컨텍스트 추적**:
  - 패널이 열려 있는 동안 에디터에서 파일을 전환하거나 커서·Visual 선택 영역을 움직이면 상단 `winbar`가 실시간으로 반영됩니다(Telescope·파일 트리 같은 플로팅/특수 버퍼는 자동 무시).
  - 질문 전송 시 직전 턴과 비교해 파일·커서·선택 영역이 **달라졌을 때만** 새 컨텍스트를 함께 전달해 토큰 낭비를 막습니다.
  - Visual 선택 후 `<leader>im`을 누르든, `<C-w>l`이나 마우스 클릭으로 패널로 바로 넘어가든 선택 영역이 그대로 다음 질문에 반영됩니다.
- **공식 헤드리스 JSONL 스트리밍 기반 멀티턴 대화**:
  - **Antigravity (`agy`)** *(검증됨)* — 상주 NDJSON `stream-json` 프로세스, 실시간 도구 실행 표시, 샌드박스 기반 읽기 전용 명령 허용, 멀티턴 세션 유지.
  - **Codex (`codex`)** *(실험적)* — `codex exec --json` + `codex exec resume --json` 멀티턴 지원 (구현 및 단위 테스트 완료, 실환경 장시간 검증은 제한적).
  - **확장 가능한 어댑터 레지스트리** — `require("instant-mate.adapters").register(...)`로 커스텀 CLI 어댑터 등록 가능 (`claude` 어댑터는 추후 지원 예정).
- **통합 Agent / Model / Effort 팝업 (`gm` / `:InstantMateModel`)** — 중앙 플로팅 팝업 하나에서 에이전트(`H/L`), 에이전트별 모델(`j/k`), 추론 강도(`h/l`)를 한 번에 선택할 수 있습니다(`agy models` 및 `codex debug models` 실시간 동적 조회, 같은 에이전트 내 대화 유지 전환, 다른 에이전트 전환 시 출력창 기록 보존, 선택한 에이전트와 에이전트별 모델/effort 모두 `stdpath("state")` 영속 저장으로 Neovim 재시작 후에도 유지).
- **응답창 `파일:라인` 즉시 점프 (`gf` / `<CR>`)** — 에이전트 답변에 언급된 파일 경로·라인 위에서 `gf` 또는 `<CR>`을 누르면 패널을 유지한 채 좌측 에디터 창에서 해당 위치로 바로 이동합니다.
- **브라우저 마크다운 · Mermaid 미리보기 (`go` / `:InstantMatePreview`)** — 질문·응답 전문을 기본 브라우저(`vim.ui.open`)로 열어 마크다운·표·Mermaid 차트(클릭 확대/축소·SVG 저장)를 깔끔하게 렌더링해 볼 수 있으며, 현재 커서가 위치한 턴으로 자동 스크롤됩니다.
- **원키 코드 블록 복사** — 응답창의 마크다운 코드 펜스 안에서 `gy`를 누르면 시스템 클립보드(`+`)에 복사됩니다.

---

## 요구 사항

- **Neovim `>= 0.10.0`**
- 로컬에 설치 및 로그인된 지원 코딩 에이전트 CLI 중 1개 이상:

| 에이전트 | CLI | 지원 상태 | 비고 |
| :--- | :--- | :--- | :--- |
| **Antigravity** | [`agy`](https://antigravity.google) | **검증됨 (주요 지원)** | 실제 Neovim 환경에서 주요 기능 및 스트리밍 동작 검증 완료 |
| **Codex** | [`codex`](https://github.com/openai/codex) | **실험적 (Experimental)** | 어댑터 및 단위 테스트 구현 완료, 실환경 검증은 제한적 |
| **Claude Code** | `claude` | **예정** | 아직 내장 미지원 (어댑터 레지스트리로 커스텀 등록 가능) |

설치 상태는 아래 명령으로 언제든 점검할 수 있습니다:

```vim
:checkhealth instant-mate
```

---

## 설치 방법

### [`lazy.nvim`](https://github.com/folke/lazy.nvim)

```lua
{
  "toyseed/instant-mate.nvim", -- 로컬 개발 시 `dir = "/path/to/instant-mate.nvim"` 사용
  cmd = { "InstantMate", "InstantMateSelect", "InstantMateModel", "InstantMatePreview", "InstantMateToggleNumber", "InstantMateClose" },
  keys = {
    { "<leader>im", mode = { "n", "x" }, desc = "InstantMate: 열기 / 포커스 / 컨텍스트 첨부" },
    { "<leader>iM", mode = { "n", "x" }, desc = "InstantMate: 에이전트 선택" },
    { "<leader>iq", mode = "n", desc = "InstantMate: 패널 닫기 및 세션 종료" },
  },
  opts = {},
}
```

### 설정 파일 수정 없이 바로 체험하기

```bash
nvim -c "set rtp+=/path/to/instant-mate.nvim" \
     -c "runtime plugin/instant-mate.lua" \
     -c "lua require('instant-mate').setup()" \
     README.ko.md
```

---

## 사용법 및 키맵

### 커맨드

| 커맨드 | 설명 |
| :--- | :--- |
| `:InstantMate [agent]` | 패널 열기 (이미 열려 있으면 스마트 포커스 전환 / Visual 선택 시 컨텍스트 첨부). `[agent]` (`antigravity`, `codex`, `auto`) 지정 시 해당 에이전트로 전환하고 기본 에이전트로 영속 저장 |
| `:InstantMateSelect` | 설치된 에이전트 중 `vim.ui.select`로 선택해 세션 시작/전환 (선택한 에이전트 영속 저장) |
| `:InstantMateModel [agent]` | 통합 Agent / Model / Effort 선택 팝업 열기 (`H/L` 에이전트, `j/k` 모델, `h/l` effort, `<CR>` 적용, `r` 새로고침). 선택한 에이전트 및 에이전트별 모델/effort가 Neovim 재시작 후에도 유지 |
| `:InstantMatePreview` | 현재 세션의 질문·응답 전문(마크다운 + Mermaid 차트)을 브라우저에서 렌더링해 열기 |
| `:InstantMateToggleNumber` | 응답창 줄번호 표시 토글 |
| `:InstantMateClose` | 패널 닫기 및 세션 영구 종료 |
| `:checkhealth instant-mate` | Neovim 버전 및 에이전트 CLI 가용성 점검 |

### 글로벌 기본 키맵

| 모드 | 키 | 동작 |
| :--- | :--- | :--- |
| Normal / Visual | `<leader>im` | **닫힘:** 패널 열기 · **에디터(Normal):** 입력창으로 복귀 · **에디터(Visual):** 선택 영역 추가 첨부 · **패널:** 에디터로 복귀 |
| Normal / Visual | `<leader>iM` | 에이전트 선택 (`:InstantMateSelect`) |
| Normal | `<leader>iq` | 어디서나 패널 닫기 및 세션 종료 (에디터에 커서가 있어도 동작) |

### 패널 내부 기본 키맵

| 영역 / 모드 | 키 | 동작 |
| :--- | :--- | :--- |
| 입력창 (Insert) | `<CR>` | 질문 전송 |
| 입력창 (Insert) | `<S-CR>` / `<C-j>` | 줄바꿈 |
| 응답창 / 입력창 (Normal) | `<Tab>` | 응답창 ↔ 입력창 포커스 전환 |
| 응답창 (Normal) | `q` | 패널 닫기 및 세션 종료 |
| 응답창 / 입력창 (Normal) | `:q` / `<C-w>q` / `<C-w>c` | 네이티브 분할 닫기 (`WinClosed`로 두 창 동시 닫기 + 세션 종료) |
| 응답창 / 입력창 (All, 스트리밍 중) | `<C-c>` | 현재 응답 생성 중단 (세션 유지; Idle 시 순정 Vim 동작) |
| 응답창 / 입력창 (Normal) | `<C-w>h` / `<C-w>p` | 에디터 윈도우로 이동 (세션 유지) |
| 응답창 (Normal) | `i` / `a` | 입력창으로 이동 후 Insert 모드 진입 |
| 응답창 (Normal) | `gy` | 커서가 위치한 마크다운 코드 블록 클립보드(`+`) 복사 |
| 응답창 (Normal) | `gf` / `gF` / `<CR>` | 답변 내 `파일:라인`·마크다운 파일 링크를 좌측 에디터 창에서 바로 열기 |
| 응답창 / 입력창 (Normal) | `gm` | 통합 Agent / Model / Effort 선택 팝업 열기 |
| 응답창 / 입력창 (Normal) | `go` | 질문·응답 전문(마크다운 + Mermaid) 브라우저 미리보기 열기 (`:InstantMatePreview`) |
| 응답창 / 입력창 (All) | `<Esc>` | **매핑 없음** (100% 순정 Vim 동작 유지) |

---

## 설정 (`setup`)

모든 옵션의 기본값은 아래와 같습니다:

```lua
require("instant-mate").setup({
  -- "auto" | "antigravity" | "codex"
  default_agent = "auto",
  agent_priority = { "antigravity", "claude", "codex" },

  -- "readonly" (기본 권장) | "edit"
  permission_mode = "readonly",
  -- 팝업에서 선택한 모델/effort를 stdpath("state")/instant-mate/state.json에 영속 저장
  persist_selection = true,
  state_file = nil,

  ui = {
    layout = "right_split",
    width = 0.33,       -- 1 미만은 화면 비율, 1 이상은 고정 컬럼 수
    min_width = 48,
    input_height = 4,
    max_input_height = 10,
    show_tool_events = true,
    output_number = true, -- 응답창 줄번호 기본 표시 (:InstantMateToggleNumber로 토글)
  },

  context = {
    always_include_filepath = true,
    include_selection = true,
    around_cursor_lines = 20,
    include_diagnostics = true,
    track_cursor = true, -- 파일 전환·커서 이동·Visual 선택 실시간 추적
  },

  agents = {
    antigravity = {
      cmd = "agy",
      model = nil,
      effort = nil, -- "none" | "low" | "medium" | "high" | "xhigh" | "max"
      models = nil, -- 오프라인 폴백용 모델 목록 (선택)
      extra_args = {},
    },
    codex = {
      cmd = "codex",
      model = nil,
      effort = nil, -- "minimal" | "low" | "medium" | "high" | "xhigh"
      models = nil, -- 팝업에 표시할 커스텀 모델 프리셋 (선택)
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

  -- 개별 키맵을 비활성화하려면 `false`로 설정
  keymaps = {
    toggle = "<leader>im",
    select_agent = "<leader>iM",
    select_model = false, -- 글로벌 단축키 기본 미등록 (패널 내 `gm` 및 `:InstantMateModel` 사용)
    close = "<leader>iq",
  },
})
```

---

## 인증 및 이용약관 안내

`instant-mate.nvim`은 **인증 비관여(auth-agnostic)** 원칙을 지킵니다:

- OAuth 토큰, 자격 증명 파일, 키체인에 일절 접근하지 않으며 벤더 HTTP API를 직접 호출하지 않습니다.
- 사용자가 로컬에 직접 설치한 수정되지 않은 공식 CLI 바이너리만 `stdio`로 실행하며, 현재 셸 환경(CLI 로그인 세션 또는 API Key 환경변수)을 그대로 상속합니다.
- 각 CLI의 인증 및 사용은 해당 제공자의 최신 이용약관(Terms of Service)을 따릅니다.

---

## 개발 및 테스트

헤드리스 Neovim 테스트 실행:

```bash
nvim --headless -u NONE -l tests/run.lua
```

상세 기능명세는 [`docs/SPEC.md`](docs/SPEC.md)에서 확인할 수 있습니다.

## 라이선스

MIT
