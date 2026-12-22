local M = {}

local preview_dir = nil
local preview_seq = 0
local cleanup_registered = false

---@param str string
---@return string
local function escape_html(str)
  return (
    str
      :gsub("&", "&amp;")
      :gsub("<", "&lt;")
      :gsub(">", "&gt;")
      :gsub('"', "&quot;")
      :gsub("'", "&#39;")
  )
end

---Encode a Lua value to JSON safe for embedding inside an HTML `<script>` tag.
---@param value any
---@return string
function M.json_for_script(value)
  local encoded = vim.json.encode(value)
  encoded = encoded:gsub("</", "<\\/")
  encoded = encoded:gsub("<!%-%-", "<\\!--")
  encoded = encoded:gsub("\226\128\168", "\\u2028")
  encoded = encoded:gsub("\226\128\169", "\\u2029")
  return encoded
end

---Find the 1-based `## You` turn index containing `cursor_line`.
---@param lines string[]
---@param cursor_line? integer 1-based line number
---@return integer? turn_index
function M.find_turn_index(lines, cursor_line)
  if type(lines) ~= "table" or #lines == 0 then
    return nil
  end
  local line_no = tonumber(cursor_line) or 1
  local turn_count = 0
  local active_turn = nil

  for i, line in ipairs(lines) do
    if line == "## You" then
      turn_count = turn_count + 1
      if i <= line_no then
        active_turn = turn_count
      end
    end
  end

  if active_turn then
    return active_turn
  end
  if turn_count > 0 then
    return 1
  end
  return nil
end

---@param opts { markdown: string, agent_label?: string, context_label?: string, active_turn?: integer, title?: string }
---@return string html
function M.build_html(opts)
  opts = opts or {}
  local markdown = type(opts.markdown) == "string" and opts.markdown or ""
  local agent_label = (type(opts.agent_label) == "string" and opts.agent_label ~= "") and opts.agent_label or "agent"
  local context_label = (type(opts.context_label) == "string" and opts.context_label ~= "") and opts.context_label or ""
  local title = opts.title
    or (
      context_label ~= "" and string.format("instant-mate [%s] · %s", agent_label, context_label)
      or string.format("instant-mate [%s]", agent_label)
    )

  local payload_json = M.json_for_script({
    markdown = markdown,
    agent_label = agent_label,
    context_label = context_label,
    active_turn = opts.active_turn,
  })

  local safe_title = escape_html(title)
  local safe_agent = escape_html(agent_label)
  local safe_context = escape_html(context_label)
  local safe_raw = escape_html(markdown)

  local context_pill = safe_context ~= ""
      and string.format('<span class="pill pill-ctx" title="%s">%s</span>', safe_context, safe_context)
    or ""

  return string.format(
    [[<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>%s</title>
  <style>
    :root {
      color-scheme: light dark;
      --bg: #ffffff;
      --bg-subtle: #f6f8fa;
      --bg-card: #ffffff;
      --fg: #1f2328;
      --fg-muted: #656d76;
      --border: #d0d7de;
      --accent: #0969da;
      --accent-soft: rgba(9, 105, 218, 0.1);
      --code-bg: #f6f8fa;
      --quote-border: #d0d7de;
      --danger-bg: #ffebe9;
      --danger-fg: #cf222e;
      --shadow: 0 8px 30px rgba(0, 0, 0, 0.14);
    }
    html[data-theme="dark"] {
      --bg: #0d1117;
      --bg-subtle: #161b22;
      --bg-card: #161b22;
      --fg: #e6edf3;
      --fg-muted: #8b949e;
      --border: #30363d;
      --accent: #58a6ff;
      --accent-soft: rgba(88, 166, 255, 0.14);
      --code-bg: #161b22;
      --quote-border: #3b434b;
      --danger-bg: rgba(248, 81, 73, 0.15);
      --danger-fg: #ff7b72;
      --shadow: 0 12px 36px rgba(0, 0, 0, 0.5);
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      background: var(--bg);
      color: var(--fg);
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "Noto Sans KR", Helvetica, Arial, sans-serif;
      font-size: 15px;
      line-height: 1.65;
    }
    header.topbar {
      position: sticky;
      top: 0;
      z-index: 20;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      padding: 10px 20px;
      background: var(--bg-subtle);
      border-bottom: 1px solid var(--border);
      backdrop-filter: blur(8px);
    }
    .topbar-left {
      display: flex;
      align-items: center;
      gap: 8px;
      min-width: 0;
      flex-wrap: wrap;
    }
    .brand {
      font-weight: 700;
      font-size: 14px;
      letter-spacing: -0.01em;
    }
    .pill {
      display: inline-block;
      padding: 2px 8px;
      border-radius: 999px;
      font-size: 12px;
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
      background: var(--accent-soft);
      color: var(--accent);
      max-width: 48vw;
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
    }
    .pill-ctx {
      background: var(--bg);
      color: var(--fg-muted);
      border: 1px solid var(--border);
    }
    .topbar-actions {
      display: flex;
      align-items: center;
      gap: 6px;
      flex-shrink: 0;
    }
    button.btn {
      appearance: none;
      border: 1px solid var(--border);
      background: var(--bg);
      color: var(--fg);
      padding: 4px 10px;
      border-radius: 6px;
      font-size: 12px;
      cursor: pointer;
      line-height: 1.4;
    }
    button.btn:hover {
      border-color: var(--accent);
      color: var(--accent);
    }
    main {
      max-width: 980px;
      margin: 0 auto;
      padding: 28px 24px 80px;
    }
    .banner {
      display: none;
      margin-bottom: 16px;
      padding: 10px 14px;
      border-radius: 8px;
      border: 1px solid var(--border);
      background: var(--bg-subtle);
      color: var(--fg-muted);
      font-size: 13px;
    }
    .banner.visible { display: block; }
    #raw-view {
      display: none;
      white-space: pre-wrap;
      word-break: break-word;
      background: var(--code-bg);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 16px;
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
      font-size: 13px;
    }
    #raw-view.visible { display: block; }
    #content.hidden { display: none; }

    /* Markdown typography */
    .markdown-body h1, .markdown-body h2, .markdown-body h3, .markdown-body h4 {
      margin-top: 1.5em;
      margin-bottom: 0.6em;
      font-weight: 650;
      line-height: 1.3;
    }
    .markdown-body h2 {
      padding-bottom: 0.3em;
      border-bottom: 1px solid var(--border);
      scroll-margin-top: 64px;
    }
    .markdown-body h2.turn-user {
      margin-top: 2em;
      color: var(--accent);
    }
    .markdown-body h2.turn-user:first-child {
      margin-top: 0;
    }
    .markdown-body p { margin: 0.7em 0; }
    .markdown-body ul, .markdown-body ol { padding-left: 1.6em; margin: 0.6em 0; }
    .markdown-body li + li { margin-top: 0.25em; }
    .markdown-body a { color: var(--accent); text-decoration: none; }
    .markdown-body a:hover { text-decoration: underline; }
    .markdown-body blockquote {
      margin: 0.8em 0;
      padding: 0.3em 1em;
      color: var(--fg-muted);
      border-left: 3px solid var(--quote-border);
      background: var(--bg-subtle);
      border-radius: 0 6px 6px 0;
    }
    .markdown-body blockquote p { margin: 0.25em 0; }
    .markdown-body code {
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
      font-size: 0.88em;
      background: var(--code-bg);
      padding: 0.15em 0.38em;
      border-radius: 5px;
    }
    .markdown-body pre {
      position: relative;
      background: var(--code-bg);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 14px 16px;
      overflow-x: auto;
      margin: 1em 0;
    }
    .markdown-body pre code {
      background: transparent;
      padding: 0;
      font-size: 13px;
      line-height: 1.55;
    }
    .code-copy-btn {
      position: absolute;
      top: 8px;
      right: 8px;
      opacity: 0.78;
    }
    .code-copy-btn:hover { opacity: 1; }
    .markdown-body table {
      width: 100%%;
      border-collapse: collapse;
      margin: 1em 0;
      display: block;
      overflow-x: auto;
    }
    .markdown-body th, .markdown-body td {
      border: 1px solid var(--border);
      padding: 7px 12px;
      text-align: left;
    }
    .markdown-body th {
      background: var(--bg-subtle);
      font-weight: 600;
    }
    .markdown-body hr {
      border: 0;
      border-top: 1px solid var(--border);
      margin: 1.6em 0;
    }

    /* Mermaid card */
    .mermaid-card {
      margin: 1.2em 0;
      border: 1px solid var(--border);
      border-radius: 10px;
      background: var(--bg-card);
      overflow: hidden;
    }
    .mermaid-toolbar {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      padding: 6px 12px;
      background: var(--bg-subtle);
      border-bottom: 1px solid var(--border);
      font-size: 12px;
      color: var(--fg-muted);
    }
    .mermaid-toolbar-actions {
      display: flex;
      align-items: center;
      gap: 6px;
    }
    .mermaid-stage {
      padding: 18px;
      overflow-x: auto;
      display: flex;
      justify-content: center;
      cursor: zoom-in;
    }
    .mermaid-stage svg {
      max-width: 100%%;
      height: auto;
    }
    .mermaid-source {
      display: none;
      margin: 0;
      border: 0;
      border-top: 1px solid var(--border);
      border-radius: 0;
    }
    .mermaid-source.visible { display: block; }
    .mermaid-error {
      padding: 12px 16px;
      background: var(--danger-bg);
      color: var(--danger-fg);
      font-size: 13px;
      white-space: pre-wrap;
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
    }

    /* Lightbox modal for Mermaid zoom/pan */
    .modal-backdrop {
      position: fixed;
      inset: 0;
      z-index: 100;
      display: none;
      flex-direction: column;
      background: rgba(0, 0, 0, 0.72);
      backdrop-filter: blur(4px);
    }
    .modal-backdrop.open { display: flex; }
    .modal-bar {
      display: flex;
      align-items: center;
      justify-content: space-between;
      padding: 10px 16px;
      background: var(--bg-subtle);
      border-bottom: 1px solid var(--border);
      color: var(--fg);
      font-size: 13px;
    }
    .modal-controls { display: flex; align-items: center; gap: 6px; }
    .modal-canvas {
      flex: 1;
      overflow: hidden;
      position: relative;
      display: flex;
      align-items: center;
      justify-content: center;
      background: var(--bg);
      cursor: grab;
      user-select: none;
    }
    .modal-canvas.dragging { cursor: grabbing; }
    .modal-inner {
      transform-origin: center center;
      transition: transform 0.06s linear;
    }
    .modal-inner svg {
      max-width: none !important;
      height: auto;
    }
  </style>
</head>
<body>
  <header class="topbar">
    <div class="topbar-left">
      <span class="brand">instant-mate</span>
      <span class="pill">%s</span>
      %s
    </div>
    <div class="topbar-actions">
      <button class="btn" id="btn-raw" type="button">Raw</button>
      <button class="btn" id="btn-theme" type="button">Theme</button>
    </div>
  </header>

  <main>
    <div class="banner" id="banner"></div>
    <article class="markdown-body" id="content"></article>
    <pre id="raw-view">%s</pre>
  </main>

  <div class="modal-backdrop" id="mermaid-modal" aria-hidden="true">
    <div class="modal-bar">
      <span>Mermaid Diagram — Scroll to zoom, drag to pan, Esc to close</span>
      <div class="modal-controls">
        <button class="btn" id="modal-zoom-out" type="button">-</button>
        <button class="btn" id="modal-zoom-reset" type="button">100%%</button>
        <button class="btn" id="modal-zoom-in" type="button">+</button>
        <button class="btn" id="modal-close" type="button">Close</button>
      </div>
    </div>
    <div class="modal-canvas" id="modal-canvas">
      <div class="modal-inner" id="modal-inner"></div>
    </div>
  </div>

  <script src="https://cdn.jsdelivr.net/npm/marked@15/marked.min.js"></script>
  <script src="https://cdn.jsdelivr.net/npm/dompurify@3/dist/purify.min.js"></script>
  <script src="https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.min.js"></script>
  <script>
    (function () {
      const DATA = %s;
      const root = document.documentElement;
      const contentEl = document.getElementById("content");
      const rawEl = document.getElementById("raw-view");
      const bannerEl = document.getElementById("banner");
      const btnRaw = document.getElementById("btn-raw");
      const btnTheme = document.getElementById("btn-theme");

      const prefersDark = window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches;
      let currentTheme = prefersDark ? "dark" : "light";
      let mermaidCards = [];
      let renderSeq = 0;

      function applyTheme(theme) {
        currentTheme = theme;
        root.setAttribute("data-theme", theme);
        btnTheme.textContent = theme === "dark" ? "Light" : "Dark";
      }

      function showBanner(msg) {
        bannerEl.textContent = msg;
        bannerEl.classList.add("visible");
      }

      // Lightbox zoom/pan modal
      const modal = document.getElementById("mermaid-modal");
      const modalCanvas = document.getElementById("modal-canvas");
      const modalInner = document.getElementById("modal-inner");
      const modalResetBtn = document.getElementById("modal-zoom-reset");
      let scale = 1, panX = 0, panY = 0, dragging = false, startX = 0, startY = 0;

      function updateModalTransform() {
        modalInner.style.transform = "translate(" + panX + "px, " + panY + "px) scale(" + scale + ")";
        modalResetBtn.textContent = Math.round(scale * 100) + "%%";
      }
      function openModal(svgHtml) {
        modalInner.innerHTML = svgHtml;
        scale = 1; panX = 0; panY = 0;
        updateModalTransform();
        modal.classList.add("open");
        modal.setAttribute("aria-hidden", "false");
      }
      function closeModal() {
        modal.classList.remove("open");
        modal.setAttribute("aria-hidden", "true");
        modalInner.innerHTML = "";
      }
      document.getElementById("modal-close").addEventListener("click", closeModal);
      document.getElementById("modal-zoom-in").addEventListener("click", function () {
        scale = Math.min(8, scale * 1.25);
        updateModalTransform();
      });
      document.getElementById("modal-zoom-out").addEventListener("click", function () {
        scale = Math.max(0.2, scale / 1.25);
        updateModalTransform();
      });
      modalResetBtn.addEventListener("click", function () {
        scale = 1; panX = 0; panY = 0;
        updateModalTransform();
      });
      modalCanvas.addEventListener("wheel", function (e) {
        e.preventDefault();
        const factor = e.deltaY < 0 ? 1.12 : 1 / 1.12;
        scale = Math.min(8, Math.max(0.2, scale * factor));
        updateModalTransform();
      }, { passive: false });
      modalCanvas.addEventListener("mousedown", function (e) {
        dragging = true;
        startX = e.clientX - panX;
        startY = e.clientY - panY;
        modalCanvas.classList.add("dragging");
      });
      window.addEventListener("mousemove", function (e) {
        if (!dragging) return;
        panX = e.clientX - startX;
        panY = e.clientY - startY;
        updateModalTransform();
      });
      window.addEventListener("mouseup", function () {
        dragging = false;
        modalCanvas.classList.remove("dragging");
      });
      window.addEventListener("keydown", function (e) {
        if (e.key === "Escape" && modal.classList.contains("open")) {
          closeModal();
        }
      });

      async function renderMermaidCard(cardInfo) {
        const { stage, source } = cardInfo;
        if (!window.mermaid) {
          stage.innerHTML = '<div class="mermaid-error">Mermaid.js could not be loaded (offline or blocked). Click "Source" to inspect the diagram code.</div>';
          return;
        }
        try {
          renderSeq += 1;
          const id = "im-mermaid-" + renderSeq;
          const result = await window.mermaid.render(id, source);
          stage.innerHTML = result.svg;
          cardInfo.svg = result.svg;
        } catch (err) {
          cardInfo.svg = null;
          const msg = (err && (err.message || String(err))) || "Mermaid syntax error";
          stage.innerHTML = "";
          const errDiv = document.createElement("div");
          errDiv.className = "mermaid-error";
          errDiv.textContent = "Mermaid render error:\n" + msg;
          stage.appendChild(errDiv);
          cardInfo.sourcePre.classList.add("visible");
        }
      }

      async function renderAllMermaid() {
        if (!window.mermaid || mermaidCards.length === 0) return;
        window.mermaid.initialize({
          startOnLoad: false,
          theme: currentTheme === "dark" ? "dark" : "default",
          securityLevel: "strict",
        });
        for (const card of mermaidCards) {
          await renderMermaidCard(card);
        }
      }

      function enhanceContent() {
        // Annotate turn headings for auto-scroll
        let turnNum = 0;
        contentEl.querySelectorAll("h2").forEach(function (h2) {
          if (h2.textContent && h2.textContent.trim() === "You") {
            turnNum += 1;
            h2.id = "turn-" + turnNum;
            h2.classList.add("turn-user");
          }
        });

        // Convert mermaid code fences into interactive diagram cards
        const codeBlocks = Array.from(contentEl.querySelectorAll("pre > code"));
        codeBlocks.forEach(function (codeEl) {
          const pre = codeEl.parentElement;
          if (!pre) return;
          const cls = codeEl.className || "";
          const isMermaid = /\blanguage-mermaid\b/i.test(cls);

          if (isMermaid) {
            const source = codeEl.textContent || "";
            const card = document.createElement("div");
            card.className = "mermaid-card";

            const bar = document.createElement("div");
            bar.className = "mermaid-toolbar";
            const label = document.createElement("span");
            label.textContent = "mermaid";
            const actions = document.createElement("div");
            actions.className = "mermaid-toolbar-actions";

            const btnExpand = document.createElement("button");
            btnExpand.type = "button";
            btnExpand.className = "btn";
            btnExpand.textContent = "Expand";

            const btnSrc = document.createElement("button");
            btnSrc.type = "button";
            btnSrc.className = "btn";
            btnSrc.textContent = "Source";

            const btnDownload = document.createElement("button");
            btnDownload.type = "button";
            btnDownload.className = "btn";
            btnDownload.textContent = "SVG";

            actions.appendChild(btnExpand);
            actions.appendChild(btnSrc);
            actions.appendChild(btnDownload);
            bar.appendChild(label);
            bar.appendChild(actions);

            const stage = document.createElement("div");
            stage.className = "mermaid-stage";
            stage.textContent = "Rendering diagram...";

            const sourcePre = document.createElement("pre");
            sourcePre.className = "mermaid-source";
            const sourceCode = document.createElement("code");
            sourceCode.textContent = source;
            sourcePre.appendChild(sourceCode);

            card.appendChild(bar);
            card.appendChild(stage);
            card.appendChild(sourcePre);
            pre.replaceWith(card);

            const cardInfo = { stage: stage, source: source, sourcePre: sourcePre, svg: null };
            mermaidCards.push(cardInfo);

            btnSrc.addEventListener("click", function () {
              sourcePre.classList.toggle("visible");
            });
            btnExpand.addEventListener("click", function () {
              if (cardInfo.svg) openModal(cardInfo.svg);
            });
            stage.addEventListener("click", function () {
              if (cardInfo.svg) openModal(cardInfo.svg);
            });
            btnDownload.addEventListener("click", function () {
              if (!cardInfo.svg) return;
              const blob = new Blob([cardInfo.svg], { type: "image/svg+xml;charset=utf-8" });
              const url = URL.createObjectURL(blob);
              const a = document.createElement("a");
              a.href = url;
              a.download = "instant-mate-diagram.svg";
              a.click();
              setTimeout(function () { URL.revokeObjectURL(url); }, 1000);
            });
          } else {
            const copyBtn = document.createElement("button");
            copyBtn.type = "button";
            copyBtn.className = "btn code-copy-btn";
            copyBtn.textContent = "Copy";
            copyBtn.addEventListener("click", function () {
              const text = codeEl.textContent || "";
              if (navigator.clipboard && navigator.clipboard.writeText) {
                navigator.clipboard.writeText(text).then(function () {
                  copyBtn.textContent = "Copied";
                  setTimeout(function () { copyBtn.textContent = "Copy"; }, 1200);
                });
              }
            });
            pre.appendChild(copyBtn);
          }
        });
      }

      btnRaw.addEventListener("click", function () {
        const showingRaw = rawEl.classList.toggle("visible");
        contentEl.classList.toggle("hidden", showingRaw);
        btnRaw.textContent = showingRaw ? "Rendered" : "Raw";
      });

      btnTheme.addEventListener("click", function () {
        applyTheme(currentTheme === "dark" ? "light" : "dark");
        renderAllMermaid();
      });

      applyTheme(currentTheme);

      if (!window.marked) {
        showBanner("Offline mode: failed to load Markdown/Mermaid renderer from CDN. Showing raw Markdown.");
        rawEl.classList.add("visible");
        contentEl.classList.add("hidden");
        return;
      }

      const rendered = window.marked.parse(DATA.markdown || "", { gfm: true, breaks: false });
      contentEl.innerHTML = window.DOMPurify ? window.DOMPurify.sanitize(rendered) : rendered;
      enhanceContent();

      renderAllMermaid().then(function () {
        if (DATA.active_turn && DATA.active_turn > 1) {
          const target = document.getElementById("turn-" + DATA.active_turn);
          if (target) {
            target.scrollIntoView({ behavior: "smooth", block: "start" });
          }
        }
      });
    })();
  </script>
</body>
</html>
]],
    safe_title,
    safe_agent,
    context_pill,
    safe_raw,
    payload_json
  )
end

local function ensure_preview_dir()
  if not preview_dir or vim.fn.isdirectory(preview_dir) ~= 1 then
    preview_dir = vim.fn.tempname() .. "-instant-mate-preview"
    vim.fn.mkdir(preview_dir, "p")
  end
  if not cleanup_registered then
    cleanup_registered = true
    vim.api.nvim_create_autocmd("VimLeavePre", {
      group = vim.api.nvim_create_augroup("InstantMatePreviewCleanup", { clear = true }),
      callback = function()
        M.cleanup()
      end,
    })
  end
  return preview_dir
end

function M.cleanup()
  if preview_dir and vim.fn.isdirectory(preview_dir) == 1 then
    pcall(vim.fn.delete, preview_dir, "rf")
  end
  preview_dir = nil
end

---Write a standalone rendered HTML preview for the given Markdown and open it in the browser.
---@param opts { markdown: string, agent_label?: string, context_label?: string, active_turn?: integer, title?: string, opener?: fun(path: string): any, string? }
---@return boolean ok, string path_or_err
function M.open(opts)
  opts = opts or {}
  if type(opts.markdown) ~= "string" or vim.trim(opts.markdown) == "" then
    return false, "no response content to preview"
  end

  local html = M.build_html(opts)
  local dir = ensure_preview_dir()
  preview_seq = preview_seq + 1
  local html_path = string.format("%s/preview-%d.html", dir, preview_seq)

  local ok_write, write_err = pcall(vim.fn.writefile, vim.split(html, "\n", { plain = true }), html_path)
  if not ok_write then
    return false, "failed to write preview HTML: " .. tostring(write_err)
  end

  local opener = opts.opener or vim.ui.open
  if type(opener) ~= "function" then
    return false, "vim.ui.open is unavailable in this Neovim version"
  end

  local ok_open, res, open_err = pcall(opener, html_path)
  if not ok_open then
    return false, tostring(res)
  end
  if res == nil and open_err then
    return false, tostring(open_err)
  end

  return true, html_path
end

return M
