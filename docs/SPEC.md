# `instant-mate.nvim` 기능명세서 (Functional Specification)

> Neovim에서 코드를 읽다가 단축키로 우측 1/3 영역에 수직 분할(`right_split`) 질문 패널을 띄워 `claude-code`, `antigravity`, `codex` 등의 코딩 에이전트와 멀티턴 질의응답을 수행하고, 패널을 닫으면 세션이 깔끔하게 종료되는 일회성(Ephemeral) AI Q&A 플러그인 명세입니다.

---

## 1. 배경 및 기존 플러그인 검토

구현에 앞서 유사한 기능을 제공하는 기존 Neovim 생태계 플러그인을 검토했습니다.

| 플러그인 | 지원 에이전트 | UI 형태 | 연동 방식 | `instant-mate.nvim`과의 차이점 |
| :--- | :--- | :--- | :--- | :--- |
| **[agentic.nvim](https://github.com/carlos-algms/agentic.nvim)** | Claude, Codex, Gemini 등 (ACP 지원) | 네이티브 마크다운 사이드바 (우/하/좌 회전) | ACP (별도 브리지 필요) | 가장 유사하나 풀 에이전틱 코딩(Diff 승인, `@` 픽커, 슬래시 커맨드, 영구 세션) 중심. Claude/Codex는 별도 ACP 브리지 설치 필요 |
| **[codecompanion.nvim](https://github.com/olimorris/codecompanion.nvim)** | 다수 LLM API + ACP 에이전트 | 채팅 버퍼(Split/Float) | HTTP API + ACP | 대형 올인원 AI 프레임워크. 설정 복잡도가 높고 영구 채팅/인라인 편집 워크플로우 중심 |
| **[sidekick.nvim](https://github.com/folke/sidekick.nvim)** | Claude, Codex, Gemini 등 다수 CLI | 내장 터미널(PTY) Split/Float | PTY + tmux/zellij | Copilot NES + CLI 터미널 래퍼. 분리된 네이티브 입력창/마크다운 뷰어가 아니며 영구 세션 지향 |
| **[claudecode.nvim](https://github.com/coder/claudecode.nvim)** / **[greggh/claude-code.nvim](https://github.com/greggh/claude-code.nvim)** | Claude Code 전용 | 터미널 Split/Float | WebSocket MCP / PTY | 단일 에이전트 전용 + 코드 편집/IDE 통합 중심 |
| **[codex.nvim](https://github.com/johnseth97/codex.nvim)** / **[neovim-codex](https://github.com/jaju/neovim-codex)** | Codex 전용 | Float / Split | PTY / app-server | 단일 에이전트 전용 |
| **[antigravity-cli.nvim](https://github.com/search?q=antigravity-cli.nvim)** 등 | Antigravity 전용 | `:terminal` Split/Float | PTY | 단일 에이전트 전용 + 터미널 임베딩 방식 |

### `instant-mate.nvim`의 차별화 포지션
1. **Zero-Bridge 멀티 에이전트**: `agy`, `claude`, `codex` CLI만 설치되어 있으면 별도 ACP 브리지나 API 키 설정 없이 기존 로그인 세션을 그대로 사용.
2. **Ephemeral & Read-Only First**: 영구 채팅 기록이나 복잡한 Diff 승인 UI를 배제하고, "코드를 읽다가 바로 묻고 패널을 닫으면 끝나는" 초경량 Q&A 경험에 집중.
3. **네이티브 Neovim 2-Pane 우측 분할 UI (`right_split`)**: 마크다운 응답 버퍼와 입력 버퍼가 분리된 네이티브 수직 분할 패널을 제공해 원본 코드를 가리지 않고 Vim 기본 윈도우 이동(`<C-w>h/l`)과 완벽히 호환.

---

## 2. 구현 가능성 및 기술 아키텍처 요약

- **요구 환경**: Neovim `>= 0.10.0` (네이티브 split window + `winbar`, `vim.system` / `vim.uv`, 내장 Treesitter Markdown 활용 → 외부 Lua 플러그인 의존성 없음).
- **에이전트별 공식 비대화형 프로토콜**:
  - **Antigravity (`agy`)**: `agy -p --input-format stream-json --output-format stream-json --mode plan` (상주 프로세스 NDJSON 양방향 스트리밍, 폴백으로 `--resume <id>` 지원; 추후 `agy acp` 확장 가능).
  - **Claude Code (`claude`)**: `claude -p --input-format stream-json --output-format stream-json --verbose --allowedTools Read,Grep,Glob` (상주 프로세스 양방향 스트리밍, 폴백으로 `--session-id` / `--resume` 지원).
  - **Codex (`codex`)**: 1턴 `codex exec --json -s read-only -C <cwd> -`, 후속 턴 `codex exec resume --json <session_id> -` (stdin으로 프롬프트 전달).
- **기본 안전 정책**: Headless 모드에서 권한 프롬프트 대기(Permission Hang)를 원천 차단하고 Q&A 목적에 맞추기 위해 기본값은 **Read-Only**로 동작하며, 파일 편집 허용은 사용자 설정 옵트인으로 분리합니다.

---

## 3. UI 형태 설계 (`right_split` 전용)

초기 버전(v1)에서는 사용성이 가장 검증된 **에디터 우측 1/3 너비의 네이티브 수직 분할(`right_split`, `botright vsplit`)** 단일 레이아웃만 먼저 지원합니다.

### 3.1 `right_split` 채택 이유
- **원본 코드 비가림**: 에디터 영역이 자동으로 좌측 2/3로 조정되므로 코드와 답변을 나란히 보며 동시에 탐색 가능.
- **표준 Vim 이동 100% 호환**: `<C-w>h`, `<C-w>l`, `vim-tmux-navigator` 등 기존 윈도우 이동 습관이 별도 우회 매핑 없이 그대로 동작.
- **팝업 충돌 없음**: 플로팅 윈도우가 아니므로 LSP Hover, Telescope, 자동완성(cmp/blink) 팝업과 Z-index 충돌이 발생하지 않음.
- **단순한 유지보수**: 커서 좌표 계산, 경계 clamp, blur/focus 보정 없이 안정적인 창 관리 가능.

### 3.2 2-Pane 레이아웃 구조 (`right_split`)

```text
┌─────────────────── Editor (2/3) ───────────────────┬─ instant-mate [agy] ── src/auth.ts:10-35 ── ⠋ ─┐
│  10  async function refreshToken() {               │ ## You                                          │
│  11    // ...                                      │ 이 함수에서 동시 요청 시 race condition 있어?   │
│  ...                                               │                                                 │
│  35  }                                             │ ## Antigravity                                  │
│                                                    │ > ⚙ Read src/auth.ts                            │
│                                                    │                                                 │
│                                                    │ 네, in-flight Promise 공유가 없어서...          │
│                                                    │ ```ts                                           │
│                                                    │ let inflight: Promise<string> | null = null;    │
│                                                    │ ```                                             │
│                                                    ├─ Ask (Enter:send | Tab:pane | C-c:stop | <leader>iq/:q:close) ──┤
│                                                    │ promise deduplication 예시 보여줘█              │
└────────────────────────────────────────────────────┴─────────────────────────────────────────────────┘
```

- **레이아웃 생성 방식**: `botright vsplit`으로 우측 1/3 너비(`width = 0.33`, 최소 폭 `min_width = 48`) 영역을 확보한 뒤, 해당 영역 내부를 수평 분할(`belowright split`)하여 상단 응답 창과 하단 입력 창으로 구성합니다.
- **상단 응답 창 (Output Pane)**:
  - `filetype = "markdown"`, `wrap = true`, `linebreak = true`, `modifiable = false`, `winfixwidth = true`.
  - 상단 `winbar`에 에이전트명, 첨부 컨텍스트(`src/auth.ts:10-35`), 현재 상태 스피너 표시.
- **하단 입력 창 (Input Pane)**:
  - 기본 4줄 높이(입력 줄 수에 따라 `max_input_height = 10`까지 자동 확장), `modifiable = true`, `winfixwidth = true`, `winfixheight = true`.
  - 상단 `winbar`에 입력 프롬프트 라벨과 핵심 키맵 힌트 표시.
- **동기화 동작**: 두 창 중 하나가 닫히면(`WinClosed`) 나머지 창도 즉시 함께 닫고 세션을 종료합니다. 터미널 크기 변경(`VimResized`) 시 우측 패널 너비(1/3 비율)를 유지합니다.

---

## 4. 명시적 닫기 및 에디터 왕복 UX 설계 (안 A: 비대칭 안전형)

`instant-mate.nvim`의 패널 닫기는 단순 숨기기(Hide)가 아니라 **일회성 세션의 영구 종료**이므로, Vim에서 키 충돌이 심한 `<Esc>`를 닫기 키로 사용하지 않고 **취소 / 포커스 이동 / 세션 종료** 3가지 동작을 명확히 분리합니다.

### 4.1 핵심 UX 규칙

| # | 영역 | 설계 규칙 (Specification) |
| :--- | :--- | :--- |
| **1** | **`<Esc>` 100% 순정 Vim 유지** | - `<Esc>`는 매핑하지 않습니다. Insert → Normal 전환, Visual 해제, 검색 하이라이트 해제 등 표준 Vim 동작을 그대로 유지하며, 습관적 `<Esc>` 연타로 세션이 날아가는 사고를 원천 차단합니다. |
| **2** | **비대칭 안전 닫기 (2-Pane 비대칭 해소)** | - **응답창 (읽기 전용, Normal)**: `q` 한 번으로 즉시 패널 닫기 + 세션 종료 (`:help`, `qf`, `neo-tree`, `trouble`과 동일한 Vim 관습).<br>- **입력창 (편집 가능)**: 단일 키 `q` 닫기를 두지 않아 프롬프트 편집 중 오타로 세션이 증발하는 문제를 방지.<br>- **두 창 공통 (Normal)**: 네이티브 분할 닫기(`:q`, `<C-w>q`, `<C-w>c`) 사용 시 `buftype = "nofile"`로 경고 없이 닫히며 `WinClosed` 훅이 나머지 창도 함께 닫고 세션을 종료. |
| **3** | **글로벌 원키 종료 (`<leader>iq`)** | - 답변을 확인하고 에디터로 돌아가 코드를 수정한 뒤, 패널로 다시 이동하지 않고도 에디터 어느 위치에서나 `<leader>iq`(`:InstantMateClose`)로 패널을 닫고 세션을 종료할 수 있습니다. |
| **4** | **생성 중단과 닫기의 분리 (`<C-c>`)** | - 응답 생성(`Streaming` / `ToolRunning`) 중에만 `<C-c>`가 현재 생성을 중단(Cancel)하고 세션을 유지합니다.<br>- `Idle` 상태에서는 `<C-c>`를 가로채지 않아 표준 Vim 동작(예: Insert 탈출)을 방해하지 않습니다. |
| **5** | **에디터 ↔ 패널 왕복 및 Visual 추가 첨부** | - **네이티브 이동**: `right_split`이므로 `<C-w>h`, `<C-w>l`, `<C-w>p` 및 `vim-tmux-navigator`로 에디터와 패널 사이를 자연스럽게 왕복합니다.<br>- **스마트 토글 (`<leader>im`)**:<br>  1) 패널 닫힘 → 새 세션 열기 (입력창 Insert 모드)<br>  2) 패널 열림 + 포커스가 **에디터 (Normal)** → 기존 세션의 입력창으로 즉시 포커스 복귀<br>  3) 패널 열림 + 포커스가 **에디터 (Visual 선택)** → 새 세션을 열지 않고 **현재 열린 세션에 새 파일 경로 + 선택 라인 정보를 추가 컨텍스트로 첨부** 후 입력창 포커스<br>  4) 패널 열림 + 포커스가 **패널** → 직전 에디터 윈도우로 포커스 이동<br>- **응답창 → 입력창 빠른 전환**: 응답창(Normal)에서 `i` / `a`를 누르면 자동으로 입력창으로 이동해 Insert 모드에 진입합니다. |

---

## 5. 상세 기능 명세 (Functional Requirements)

### F1. 컨텍스트 자동 수집 (Context Injection)

패널을 열거나(또는 Visual 선택으로 추가 컨텍스트를 첨부할 때) 커서가 위치하던 에디터 버퍼의 컨텍스트를 캡처합니다.

#### 필수 수집 항목
1. **파일 경로 (`file_path`)**:
   - 커서가 위치하던 버퍼의 **프로젝트 루트(`cwd`) 기준 상대 경로** (루트 외부 파일이면 절대 경로, 미저장 버퍼면 `[No Name]`).
   - 절대 경로도 메타데이터로 함께 보관해 에이전트가 정확히 파일을 참조할 수 있게 함.
2. **선택 영역 정보 (`selection`, Visual 모드 호출 시 필수)**:
   - 선택 시작 라인(`start_line`) 및 종료 라인(`end_line`) (1-based inclusive).
   - 선택된 원문 코드 스니펫 및 해당 버퍼의 `filetype`.
   - 헤더에 `src/auth/token.ts:10-35` 형태로 즉시 표시.
3. **보조 컨텍스트 (Normal 모드 호출 시)**:
   - 현재 커서 라인 번호(`cursor_line`) — 헤더에 `src/auth/token.ts:42` 형태로 표시.
   - 커서 기준 주변 코드(`around_cursor_lines`, 기본 ±20줄, `0`으로 비활성화 가능).
   - 커서/선택 영역 내 LSP 진단 메시지(`include_diagnostics = true` 기본값).
4. **작업 디렉토리 (`cwd`)**:
   - `vim.fs.root(bufnr, { ".git", "package.json", "pyproject.toml", "Cargo.toml", "go.mod" })`로 탐지하며, 없을 경우 버퍼 디렉토리 또는 `vim.fn.getcwd()` 사용.

#### 프롬프트 컨텍스트 주입 포맷 예시 (첫 턴 또는 추가 첨부 시)
```markdown
[Editor Context]
- File: src/auth/token.ts
- Selected Lines: 10-35
- Language: typescript

```typescript
// lines 10-35 content
```

[User Question]
이 함수에서 refresh token 만료 시 race condition 가능성이 있어?
```
- Normal 모드(선택 영역 없음)인 경우 `Selected Lines` 대신 `Cursor Line: 42`와 파일 경로를 전달합니다.
- **실시간 컨텍스트 추적 (`track_cursor = true`)**: 패널이 열려 있는 동안 에디터에서 다른 파일로 이동하거나 커서/Visual 선택 영역을 바꾸면 상단 `winbar`가 실시간으로 갱신되며, 다음 질문 전송 시 직전 턴과 컨텍스트가 달라졌을 때만 새 컨텍스트를 자동으로 함께 전달합니다. 플로팅 창이나 특수 버퍼(`buftype ~= ""`)는 무시합니다.

---

### F2. 일회성 세션 생명주기 (Ephemeral Session Lifecycle)

```mermaid
stateDiagram-v2
    [*] --> Idle: 패널 열기 (컨텍스트 캡처)
    Idle --> Streaming: 질문 전송
    Streaming --> ToolRunning: 도구 실행 이벤트
    ToolRunning --> Streaming: 도구 완료
    Streaming --> Idle: 응답 완료
    Streaming --> Idle: Ctrl-C (생성 중단)
    Idle --> Closed: q (응답창) / :q / <C-w>q / <leader>iq
    Streaming --> Closed: q (응답창) / :q / <C-w>q / <leader>iq
    Closed --> [*]: 자식 프로세스 종료 및 상태 완전 폐기
```

- **단일 활성 세션**: Neovim 인스턴스당 1개의 활성 세션을 유지합니다.
- **세션 종료 정리 (`Session:close()`)**:
  1. 실행 중인 에이전트 프로세스에 `SIGTERM` 전송 → 500ms 내 미종료 시 `SIGKILL`.
  2. 스피너 타이머, 윈도우/버퍼 로컬 autocmd(`WinClosed`, `VimResized`) 해제.
  3. 응답/입력 윈도우와 스크래치 버퍼(`bufhidden = "wipe"`) 삭제.
  4. `session_id`, 컨텍스트 스냅샷, 대화 버퍼 상태 초기화.
  5. 직전 에디터 윈도우로 포커스 복귀.

---

### F3. 실시간 스트리밍 & 응답 UI 기능

- **실시간 마크다운 스트리밍**: JSONL 스트림을 라인 버퍼링해 텍스트 델타를 응답 버퍼에 실시간 반영.
- **질문 상단 고정 스크롤 (자동 스크롤 없음)**: 새 질문을 전송할 때만 해당 질문(`## You`)이 응답 창 맨 위로 오도록 스크롤하고, 답변이 스트리밍되는 동안에는 자동 스크롤하지 않아 긴 답변도 처음부터 자연스럽게 읽을 수 있음.
- **도구 실행 표시**: 에이전트가 `Read`, `Grep`, `Glob` 등 도구를 호출할 때 헤더 스피너 및 간결한 인용 라인(`> ⚙ Read src/auth/token.ts`)으로 진행 상황 노출 (`ui.show_tool_events = true`).
- **코드 블록 복사**: 응답 창에서 마크다운 코드 펜스 위에 커서를 두고 `gy`를 누르면 코드 본문을 클립보드(`+`)에 복사.

---

### F4. 멀티 에이전트 어댑터 인터페이스

```lua
---@class InstantMateAdapter
---@field name string
---@field binary string
---@field is_available fun(): boolean, string?
---@field create_session fun(opts: SessionOpts): AdapterSession

---@class AdapterSession
---@field send fun(self, prompt: string, callbacks: StreamCallbacks)
---@field cancel fun(self)
---@field close fun(self)
```

| 어댑터 | 기본 실행 전략 | 멀티턴 유지 | Read-Only 기본 플래그 |
| :--- | :--- | :--- | :--- |
| **`antigravity`** | `agy -p --input-format stream-json --output-format stream-json` | 상주 프로세스 stdin NDJSON (폴백 `--resume <id>`) | `--mode plan` |
| **`claude`** | `claude -p --input-format stream-json --output-format stream-json --verbose` | 상주 프로세스 stdin NDJSON (폴백 `--resume <id>`) | `--allowedTools Read,Grep,Glob` |
| **`codex`** | `codex exec --json -C <cwd> -` | 2턴+: `codex exec resume --json <session_id> -` | `-s read-only` |

---

### F5. 명령어 및 키맵

#### User Commands
| 명령어 | 설명 |
| :--- | :--- |
| `:InstantMate [agent]` | 패널 열기 (이미 열려 있으면 에디터↔패널 스마트 포커스 전환; Visual 호출 시 컨텍스트 첨부). `[agent]` 지정 시 해당 에이전트로 전환하고 기본 에이전트로 영속 저장 |
| `:InstantMateSelect` | 설치된 에이전트 목록에서 선택해 세션 시작/전환 (선택한 에이전트 영속 저장) |
| `:InstantMateModel [agent]` | 통합 중앙 플로팅 팝업으로 에이전트(`H/L`), 에이전트별 모델(`j/k`), 추론 강도(`h/l`) 선택 (Neovim 재시작 후에도 유지) |
| `:InstantMateClose` | 현재 패널 닫기 및 세션 종료 |
| `:checkhealth instant-mate` | Neovim 버전 및 `agy`, `claude`, `codex` CLI 가용성 점검 |

#### 글로벌 기본 키맵
| 모드 | 키 | 동작 | 성격 |
| :--- | :--- | :--- | :--- |
| Normal / Visual | `<leader>im` | 패널 열기 / 에디터↔패널 스마트 포커스 / Visual 컨텍스트 첨부 | 비파괴적 (세션 유지) |
| Normal / Visual | `<leader>iM` | 설치된 에이전트 선택 후 세션 시작 (`:InstantMateSelect`) | 비파괴적 |
| Normal | `<leader>iq` | 패널 닫기 및 세션 종료 (`:InstantMateClose`, 에디터에서도 동작) | 명시적 종료 |

#### 패널 내부 기본 키맵
| 영역 / 모드 | 키 | 동작 |
| :--- | :--- | :--- |
| 입력창 (Insert) | `<CR>` | 질문 전송 |
| 입력창 (Insert) | `<S-CR>` / `<C-j>` | 줄바꿈 |
| 입력창 / 응답창 (Normal) | `<Tab>` | 입력창 ↔ 응답창 포커스 전환 |
| 응답창 (Normal) | `q` | 패널 닫기 및 세션 종료 |
| 입력창 / 응답창 (Normal) | `:q` / `<C-w>q` / `<C-w>c` | 네이티브 분할 닫기 (`WinClosed`로 두 창 동시 닫기 + 세션 종료) |
| 입력창 / 응답창 (All, 스트리밍 중) | `<C-c>` | 현재 응답 생성 중단 (세션 유지; Idle 시 순정 Vim 동작) |
| 입력창 / 응답창 (Normal) | `<C-w>h` / `<C-w>p` | 원본 에디터 윈도우로 포커스 이동 (네이티브 split 기본 동작, 세션 유지) |
| 응답창 (Normal) | `i` / `a` | 입력창으로 이동 후 Insert 모드 진입 |
| 응답창 (Normal) | `gy` | 현재 마크다운 코드 블록 클립보드 복사 |
| 응답창 (Normal) | `gf` / `gF` / `<CR>` | 답변 내 `파일:라인`·마크다운 링크 참조를 좌측 에디터 창에서 바로 열기 (`winfixbuf`로 응답창 버퍼 보호) |
| 입력창 / 응답창 (Normal) | `gm` | 통합 Agent / Model / Effort 선택 팝업 열기 (`H/L` 에이전트, `j/k` 모델, `h/l` effort, `<CR>` 적용, `r` 새로고침) |
| 입력창 / 응답창 (All) | `<Esc>` | 매핑 없음 (100% 순정 Vim 동작 유지) |

---

### F6. 설정 스키마 (`require("instant-mate").setup`)

```lua
require("instant-mate").setup({
  -- "auto" | "antigravity" | "claude" | "codex"
  default_agent = "auto",
  agent_priority = { "antigravity", "claude", "codex" },

  -- "readonly" (기본 권장) | "edit"
  permission_mode = "readonly",
  -- 팝업에서 선택한 모델/effort를 stdpath("state")/instant-mate/state.json에 영속 저장
  persist_selection = true,
  state_file = nil,

  ui = {
    layout = "right_split",  -- v1은 우측 1/3 수직 분할 전용
    width = 0.33,            -- 우측 1/3 비율 (또는 고정 컬럼 수)
    min_width = 48,
    input_height = 4,
    max_input_height = 10,
    show_tool_events = true,
  },

  context = {
    always_include_filepath = true,
    include_selection = true,
    around_cursor_lines = 20,
    include_diagnostics = true,
    track_cursor = true,
  },

  agents = {
    antigravity = { cmd = "agy", model = nil, effort = nil, models = nil, extra_args = {} },
    claude = { cmd = "claude", model = nil, effort = nil, models = nil, allowed_tools = { "Read", "Grep", "Glob" }, extra_args = {} },
    codex = { cmd = "codex", model = nil, effort = nil, models = nil, sandbox = "read-only", extra_args = {} },
  },

  keymaps = {
    toggle = "<leader>im",       -- Normal & Visual 모드 공통 (열기 / 스마트 포커스 / Visual 첨부)
    select_agent = "<leader>iM",
    select_model = false,        -- 글로벌 단축키 기본 미등록 (패널 내 `gm` 및 `:InstantMateModel` 사용)
    close = "<leader>iq",        -- 글로벌 닫기 및 세션 종료
  },
})
```

---

## 6. 디렉토리 구조 및 구현 로드맵

### 6.1 디렉토리 구조
```text
instant-mate.nvim/
├── docs/
│   └── SPEC.md
├── plugin/
│   └── instant-mate.lua          # User commands 등록
├── lua/
│   └── instant-mate/
│       ├── init.lua              # setup(), 공개 API
│       ├── config.lua            # 기본 설정 및 병합/검증
│       ├── context.lua           # 파일 경로, Visual 선택 라인/코드, 진단 수집
│       ├── session.lua           # 일회성 세션 상태 머신 및 프로세스 정리
│       ├── ui.lua                # 2-Pane 우측 분할 UI (right_split, winbar, 스트리밍 렌더링)
│       ├── health.lua            # :checkhealth instant-mate
│       └── adapters/
│           ├── init.lua          # 어댑터 레지스트리 및 자동 탐색
│           ├── base.lua          # JSONL 버퍼링, 프로세스 spawn/SIGTERM/SIGKILL 헬퍼
│           ├── antigravity.lua   # agy 어댑터
│           ├── claude.lua        # claude-code 어댑터
│           └── codex.lua         # codex 어댑터
└── tests/                        # JSON 파서, 컨텍스트 추출, 세션 상태 유닛 테스트
```

### 6.2 구현 단계
1. **Phase 1 (MVP)**: `config`, `context`, `ui` (`right_split` 2-Pane UI + 스마트 포커스 왕복 + 안 A 닫기 UX(`q`/`:q`/`<leader>iq`)), `session`, `adapters/antigravity` & `adapters/codex` 로컬 실구동 검증.
2. **Phase 2 (Multi-Agent & Polish)**: `adapters/claude`, 코드블록 복사(`gy`), 도구 호출 상태 UI, `:checkhealth`, 유닛 테스트.
3. **Phase 3 (선택 확장)**: ACP 어댑터(`agy acp`) 지원, 선택적 플로팅 레이아웃 추가, 긴 작업 시 TUI 세션 승격(Handoff).
