(() => {
  // 1. Sharp Dark / Light Theme Toggle (Dark default)
  const root = document.documentElement;
  const themeBtns = document.querySelectorAll("[data-scheme]");

  function applyTheme(theme) {
    root.setAttribute("data-theme", theme);
    themeBtns.forEach((btn) => {
      const active = btn.getAttribute("data-scheme") === theme;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-checked", String(active));
    });
    try {
      localStorage.setItem("pluto-brutalist-theme", theme);
    } catch (_) {}
  }

  const saved = (() => {
    try { return localStorage.getItem("pluto-brutalist-theme"); } catch (_) { return null; }
  })();
  applyTheme(saved === "light" ? "light" : "dark");

  themeBtns.forEach((btn) => {
    btn.addEventListener("click", () => applyTheme(btn.getAttribute("data-scheme") || "dark"));
  });

  // 2. Embedded 18-Pack Explorer
  const packs = [
    {
      id: "typescript",
      label: "TypeScript",
      sub: "tsgo + oxlint",
      badge: "TSGO + OXLINT · OXFMT",
      toml: `[pack]
id = "typescript"
name = "TypeScript"
version = "0.1.0"

[language]
extensions = ["ts", "tsx", "mts", "cts"]
tab_size = 2

[treesitter]
repository = "https://github.com/tree-sitter/tree-sitter-typescript"
subpath = "typescript"
symbol = "tree_sitter_typescript"

[[lsp]]
name = "tsgo"
binary = "tsgo"
args = ["--lsp", "--stdio"]
root_markers = ["tsconfig.json", "package.json", ".git"]

[[lsp]]
name = "oxlint"
binary = "oxlint"
args = ["--lsp"]

[formatter]
command = "oxfmt"
args = ["--stdin-filepath", "$FILE"]`
    },
    {
      id: "python",
      label: "Python",
      sub: "ty + ruff",
      badge: "TY + RUFF",
      toml: `[pack]
id = "python"
name = "Python"
version = "0.1.0"

[language]
extensions = ["py", "pyi"]
tab_size = 4

[treesitter]
repository = "https://github.com/tree-sitter/tree-sitter-python"
symbol = "tree_sitter_python"

[[lsp]]
name = "ty"
binary = "ty"
args = ["server"]
root_markers = ["pyproject.toml", ".git"]

[[lsp]]
name = "ruff"
binary = "ruff"
args = ["server"]

[formatter]
command = "ruff"
args = ["format", "--stdin-filename", "$FILE", "-"]`
    },
    {
      id: "rust",
      label: "Rust",
      sub: "rust-analyzer",
      badge: "RUST-ANALYZER · RUSTFMT",
      toml: `[pack]
id = "rust"
name = "Rust"
version = "0.1.0"

[language]
extensions = ["rs"]
tab_size = 4

[treesitter]
repository = "https://github.com/tree-sitter/tree-sitter-rust"
symbol = "tree_sitter_rust"

[[lsp]]
name = "rust-analyzer"
binary = "rust-analyzer"
root_markers = ["Cargo.toml", ".git"]

[lsp.install]
strategy = "github-release" # $PATH preferred first
repo = "rust-lang/rust-analyzer"

[formatter]
command = "rustfmt"
args = ["--edition", "2024"]`
    },
    {
      id: "swift",
      label: "Swift",
      sub: "sourcekit-lsp",
      badge: "SOURCEKIT-LSP · SWIFT-FORMAT",
      toml: `[pack]
id = "swift"
name = "Swift"
version = "0.1.0"

[language]
extensions = ["swift"]
tab_size = 4

[treesitter]
repository = "https://github.com/alex-pinkus/tree-sitter-swift"
symbol = "tree_sitter_swift"

[[lsp]]
name = "sourcekit-lsp"
binary = "xcrun"
args = ["sourcekit-lsp"]
root_markers = ["Package.swift", ".git"]

[formatter]
command = "xcrun"
args = ["swift-format", "format"]`
    },
    {
      id: "go",
      label: "Go",
      sub: "gopls",
      badge: "GOPLS · GOFMT",
      toml: `[pack]
id = "go"
name = "Go"
version = "0.1.0"

[language]
extensions = ["go"]
tab_size = 4

[treesitter]
repository = "https://github.com/tree-sitter/tree-sitter-go"
symbol = "tree_sitter_go"

[[lsp]]
name = "gopls"
binary = "gopls"
root_markers = ["go.mod", ".git"]

[formatter]
command = "gofmt"`
    },
    {
      id: "cpp",
      label: "C / C++",
      sub: "clangd",
      badge: "CLANGD · CLANG-FORMAT",
      toml: `[pack]
id = "cpp"
name = "C / C++"
version = "0.1.0"

[language]
extensions = ["c", "h", "cc", "cpp", "hpp", "m", "mm"]
tab_size = 2

[treesitter]
repository = "https://github.com/tree-sitter/tree-sitter-cpp"
symbol = "tree_sitter_cpp"

[[lsp]]
name = "clangd"
binary = "clangd"
root_markers = ["compile_commands.json", ".git"]

[formatter]
command = "clang-format"`
    },
    {
      id: "markdown",
      label: "Markdown",
      sub: "soft_wrap",
      badge: "SOFT_WRAP = TRUE",
      toml: `[pack]
id = "markdown"
name = "Markdown"
version = "0.1.0"

[language]
extensions = ["md", "mdx"]
soft_wrap = true # Per-language override

[treesitter]
repository = "https://github.com/tree-sitter-grammars/tree-sitter-markdown"
subpath = "tree-sitter-markdown"
symbol = "tree_sitter_markdown"

[[lsp]]
name = "marksman"
binary = "marksman"
args = ["server"]`
    },
    {
      id: "more",
      label: "+11 More",
      sub: "zig · lua · web",
      badge: "18 TOTAL PACKS",
      toml: `# Additional embedded packs in resources/packs/ (all dormant until enabled):

- javascript (tsgo + oxlint · oxfmt)
- json       (vscode-json-language-server)
- yaml       (yaml-language-server)
- toml       (taplo)
- html       (vscode-html-language-server + JS/CSS injections)
- css        (vscode-css-language-server)
- bash       (bash-language-server)
- zig        (zls · zig fmt)
- lua        (lua-language-server)`
    }
  ];

  function highlightToml(text) {
    return text
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .split("\n")
      .map((line) => {
        if (/^\s*#/.test(line)) return `<span class="t-comment">${line}</span>`;
        if (/^\s*\[+[^\]]+\]+/.test(line)) {
          return line.replace(/^(\s*\[+[^\]]+\]+)(.*)$/, '<span class="t-section">$1</span><span class="t-comment">$2</span>');
        }
        return line.replace(/^(\s*[a-zA-Z0-9_.-]+)(\s*=\s*)(.+)$/, (_, k, eq, val) => {
          const [rawVal, ...commentParts] = val.split(" #");
          const comment = commentParts.length ? ` <span class="t-comment">#${commentParts.join(" #")}</span>` : "";
          const styledVal = rawVal
            .replace(/"([^"]*)"/g, '<span class="t-str">"$1"</span>')
            .replace(/\b(true|false|\d+)\b/g, '<span class="t-num">$1</span>');
          return `<span class="t-key">${k}</span>${eq}${styledVal}${comment}`;
        });
      })
      .join("\n");
  }

  const tilesEl = document.getElementById("packTiles");
  const packTitleEl = document.getElementById("packFileTitle");
  const packBadgeEl = document.getElementById("packMetaBadge");
  const packCodeEl = document.getElementById("packCodeOutput");

  function renderPack(pack) {
    if (packTitleEl) {
      packTitleEl.textContent = pack.id === "more"
        ? "resources/packs/ · embedded catalog"
        : `resources/packs/${pack.id}/pack.toml`;
    }
    if (packBadgeEl) packBadgeEl.textContent = pack.badge;
    if (packCodeEl) packCodeEl.innerHTML = highlightToml(pack.toml);
  }

  if (tilesEl) {
    packs.forEach((pack, idx) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `pack-tile${idx === 0 ? " active" : ""}`;
      btn.setAttribute("role", "tab");
      btn.setAttribute("aria-selected", String(idx === 0));
      btn.innerHTML = `<span>${pack.label}</span><small>${pack.sub}</small>`;
      btn.addEventListener("click", () => {
        tilesEl.querySelectorAll(".pack-tile").forEach((el) => {
          const active = el === btn;
          el.classList.toggle("active", active);
          el.setAttribute("aria-selected", String(active));
        });
        renderPack(pack);
      });
      tilesEl.appendChild(btn);
    });
    renderPack(packs[0]);
  }

  // 3. Copy Buttons
  document.querySelectorAll("[data-copy-target]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const id = btn.getAttribute("data-copy-target");
      const el = id ? document.getElementById(id) : null;
      if (!el) return;
      try {
        await navigator.clipboard.writeText(el.innerText);
        const orig = btn.textContent;
        btn.textContent = "Copied";
        setTimeout(() => { btn.textContent = orig; }, 1600);
      } catch (_) {}
    });
  });
})();
