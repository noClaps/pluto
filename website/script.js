(() => {
  // 1. Apple Developer / CodeEdit Light | Dark | Auto Control
  const root = document.documentElement;
  const segButtons = document.querySelectorAll("[data-scheme]");
  const mediaQuery = window.matchMedia("(prefers-color-scheme: dark)");

  function applyScheme(scheme) {
    const resolved = scheme === "auto" ? (mediaQuery.matches ? "dark" : "light") : scheme;
    root.setAttribute("data-theme", resolved);
    segButtons.forEach((btn) => {
      const active = btn.getAttribute("data-scheme") === scheme;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-checked", String(active));
    });
    try {
      localStorage.setItem("pluto-scheme", scheme);
    } catch (_) {}
  }

  const saved = (() => {
    try { return localStorage.getItem("pluto-scheme"); } catch (_) { return null; }
  })();
  applyScheme(saved === "light" || saved === "dark" || saved === "auto" ? saved : "dark");

  segButtons.forEach((btn) => {
    btn.addEventListener("click", () => applyScheme(btn.getAttribute("data-scheme") || "dark"));
  });

  mediaQuery.addEventListener("change", () => {
    const cur = (() => {
      try { return localStorage.getItem("pluto-scheme"); } catch (_) { return "dark"; }
    })();
    if (cur === "auto") applyScheme("auto");
  });

  // 2. Embedded Language Pack Explorer
  const packs = [
    {
      id: "typescript",
      label: "TypeScript",
      badge: "Multi-LSP · tsgo + oxlint",
      toml: `[pack]
id = "typescript"
name = "TypeScript"
kind = "language"

[language]
extensions = ["ts", "tsx", "mts", "cts"]
tab_size = 2

[treesitter]
repository = "https://github.com/tree-sitter/tree-sitter-typescript"
subpath = "typescript"
symbol = "tree_sitter_typescript"

[treesitter.queries]
highlights = "https://raw.githubusercontent.com/nvim-treesitter/nvim-treesitter/<rev>/queries/typescript/highlights.scm"
injections = "https://raw.githubusercontent.com/nvim-treesitter/nvim-treesitter/<rev>/queries/typescript/injections.scm"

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
      badge: "Multi-LSP · ty + ruff",
      toml: `[pack]
id = "python"
name = "Python"
kind = "language"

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
      id: "swift",
      label: "Swift",
      badge: "sourcekit-lsp · swift-format",
      toml: `[pack]
id = "swift"
name = "Swift"
kind = "language"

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
      id: "rust",
      label: "Rust",
      badge: "rust-analyzer · rustfmt",
      toml: `[pack]
id = "rust"
name = "Rust"
kind = "language"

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
      id: "go",
      label: "Go",
      badge: "gopls · gofmt",
      toml: `[pack]
id = "go"
name = "Go"
kind = "language"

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
      badge: "clangd · clang-format",
      toml: `[pack]
id = "cpp"
name = "C / C++"
kind = "language"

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
      badge: "soft_wrap = true · Injections",
      toml: `[pack]
id = "markdown"
name = "Markdown"
kind = "language"

[language]
extensions = ["md", "mdx"]
soft_wrap = true

[treesitter]
repository = "https://github.com/tree-sitter-grammars/tree-sitter-markdown"
subpath = "tree-sitter-markdown"
symbol = "tree_sitter_markdown"

[treesitter.queries]
highlights = "https://raw.githubusercontent.com/nvim-treesitter/nvim-treesitter/<rev>/queries/markdown/highlights.scm"
injections = "https://raw.githubusercontent.com/nvim-treesitter/nvim-treesitter/<rev>/queries/markdown/injections.scm"

[[lsp]]
name = "marksman"
binary = "marksman"
args = ["server"]`
    },
    {
      id: "more",
      label: "+11 More",
      badge: "All Dormant by Default",
      toml: `# Additional embedded language packs in Resources/Packs/:
# All ship dormant and install nothing until enabled in Pluto.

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

  const pillsContainer = document.getElementById("packPills");
  const packFileTitle = document.getElementById("packFileTitle");
  const packMetaBadge = document.getElementById("packMetaBadge");
  const packCodeOutput = document.getElementById("packCodeOutput");

  function renderPack(pack) {
    if (packFileTitle) {
      packFileTitle.textContent = pack.id === "more"
        ? "Resources/Packs/ (Embedded Catalog)"
        : `Resources/Packs/${pack.id}/pack.toml`;
    }
    if (packMetaBadge) packMetaBadge.textContent = pack.badge;
    if (packCodeOutput) packCodeOutput.innerHTML = highlightToml(pack.toml);
  }

  if (pillsContainer) {
    packs.forEach((pack, index) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `pack-pill${index === 0 ? " active" : ""}`;
      btn.textContent = pack.label;
      btn.setAttribute("role", "tab");
      btn.setAttribute("aria-selected", String(index === 0));
      btn.addEventListener("click", () => {
        pillsContainer.querySelectorAll(".pack-pill").forEach((el) => {
          const active = el === btn;
          el.classList.toggle("active", active);
          el.setAttribute("aria-selected", String(active));
        });
        renderPack(pack);
      });
      pillsContainer.appendChild(btn);
    });
    renderPack(packs[0]);
  }

  // 3. Copy-to-Clipboard
  document.querySelectorAll("[data-copy-target]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const targetId = btn.getAttribute("data-copy-target");
      const el = targetId ? document.getElementById(targetId) : null;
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
