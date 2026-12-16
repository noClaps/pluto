# Pluto — Architecture & v1.0 Specification

Pluto is a fast, minimal, macOS-native code editor built with **Rust and GPUI (`gpui-kit`)**. It aims for Zed/Sublime-class 120Hz responsiveness and crisp macOS craft, with **all language support defined as declarative-only TOML packs**—declared in the Pluto repo and embedded in the app bundle, staying dormant (installing nothing) until explicitly enabled inside the editor.

---

## 1. Design Decisions Summary

| Area | Decision |
| --- | --- |
| **Platform** | macOS 27.0+ only (`aarch64-apple-darwin`, Metal via GPUI; `CFBundleIdentifier`: `dev.zerolimits.pluto`; `0BSD` license; no cross-platform portability overhead) |
| **Stack** | **Rust + GPUI** via **`gpui-kit`** (75+ GPU-accelerated UI primitives, docking/splits, AccessKit accessibility) + custom GPUI elements for the code editor, diff viewer, and terminal canvases |
| **Dependencies** | Idiomatic, battle-tested Rust crates (`gpui-kit`, `ropey`, `tree-sitter`, `libghostty-vt`, `toml` + `serde`, `ignore`, `nucleo-matcher`, `similar`, `notify`, `lsp-types`, `tokio`); hand-roll only if profiling shows a bottleneck |
| **Build & Packaging** | Cargo multi-crate workspace (`Cargo.toml` + committed `Cargo.lock`) + `Makefile` (`make build`, `make test`, `make app`, `make install` → `/Applications/Pluto.app` + `/usr/local/bin/pluto` CLI symlink, UTI "Open With Pluto", programmatic CoreGraphics/SVG `AppIcon.icns` generated at build time, ad-hoc `codesign`) + `.github/workflows/ci.yml` (`cargo test` & `cargo clippy` on `macos-latest`) |
| **Visual Chrome** | Zed-style unified GPUI titlebar (macOS traffic lights, document title, `Code \| Git` mode switch, activity spinner) + subtle macOS vibrancy (`WindowBackgroundAppearance::Blurred`) in the sidebar + slim bottom status bar + subtle top editor breadcrumb bar |
| **Document Model** | UTF-8 B-tree Rope (`ropey`, with O(log n) byte/char/UTF-16/line indexing and O(1) CoW `.clone()` snapshots) |
| **Editing & Keybinds** | Standard macOS editing + multi-cursor + Zed-style keybinds (no modal Vim mode); SF Mono 13pt, 1.45 line height default |
| **Syntax & Intelligence** | Multi-LSP per language (`[[lsp]]`) with LSP semantic tokens + Tree-sitter fallback; `$PATH`-first resolution > `github-release` > managed runtimes (`cargo`/`go`/`uv`/`pip`/`npm`) |
| **Extensibility** | Declarative-only TOML language packs declared in-repo & embedded in `Pluto.app` (no external/user packs), dormant until enabled in-editor; on enable, fetches & builds Tree-sitter C grammars via `clang`, downloads pinned `nvim-treesitter` queries with local fallback, and installs LSP/formatter tools if not on `$PATH` |
| **Multi-Window & CLI** | One workspace/folder per window + bundled `pluto` CLI binary talking to running app via Unix socket IPC |
| **Viewport & Layout** | 120Hz Metal GPU rendering via GPUI (CoreText shaping on macOS), smooth pixel-level trackpad scrolling with inertia, animated cursor gliding, code folding (`folds.scm`), soft wrap off by default (per-language `pack.toml` override), unified virtual text (inlay hints + end-of-line diagnostics), scrollbar markers (no minimap) |
| **Persistence & Files** | Auto-save on focus loss by default + Hot Exit; UTF-8 native (LF/CRLF preserved), read-only lossy preview for invalid UTF-8, large-file guardrails |
| **Workspace UI** | File explorer sidebar (`Cmd+B`), tabs & split panes, fuzzy file finder (`Cmd+P`), command palette (`Cmd+Shift+P`), symbol nav (`Cmd+Shift+O`, `Cmd+T`, `Ctrl+G`), parallel Project Search & Replace tab (`Cmd+Shift+F`), bottom drawer for Ghostty terminal (`Cmd+J` / ``Ctrl+` ``) & Diagnostics (`Shift+Esc` full-screen), dedicated Lazygit-style Git View (`Cmd+Shift+G`) |
| **Config & Appearance** | `~/.config/pluto/config.toml`, `keymap.toml`, and optional `.pluto/config.toml` with live reload; built-in **Xcode Default Light & Dark** syntax palettes (no theme config), automatically following macOS light/dark appearance |

---

## 2. Cargo Workspace Architecture

Pluto is organized as a multi-crate Cargo workspace so core subsystems can be unit-tested headlessly (`cargo test`) without opening a GPUI window.

```text
pluto/
├── .github/workflows/
│   ├── ci.yml                   # macOS-latest CI running cargo test & cargo clippy
│   └── deploy-website.yml       # GitHub Pages deployment for website/
├── LICENSE                      # 0BSD license
├── Cargo.toml                   # Workspace manifest
├── Cargo.lock                   # Committed for reproducible builds
├── Makefile                     # make build / test / app / install
├── scripts/
│   ├── gen-icon.swift           # Programmatically generates AppIcon.icns via CoreGraphics + iconutil
│   └── bundle.sh                # Assembles Pluto.app (Info.plist, AppIcon.icns, embedded packs, ad-hoc codesign)
├── resources/
│   ├── Info.plist
│   ├── defaults/                # Default config.toml, keymap.toml
│   └── packs/                   # Embedded declarative language packs (dormant until enabled)
└── crates/
    ├── pluto_core/              # Ropey wrapper, selections, multi-cursor, edit ops, undo/redo, Hot Exit
    ├── pluto_config/            # TOML config/keymap models, .pluto/config.toml layering, Xcode Light/Dark palettes, notify watcher
    ├── pluto_packs/             # Declarative pack loader, clang Tree-sitter builder, dlopen/libloading, query & injection runner
    ├── pluto_lsp/               # Multi-LSP JSON-RPC client (tokio + lsp-types), $PATH-first installer, managed runtimes, formatters
    ├── pluto_git/               # Async system `git` CLI wrapper, histogram diff + `similar` word diff, interactive rebase & reflog undo
    ├── pluto_terminal/          # `libghostty-vt` + `portable-pty` terminal state & GPUI terminal canvas
    ├── pluto_workspace/         # Project tree, FSEvents (`notify`), `nucleo-matcher` fuzzy finder, `ignore` parallel search
    ├── pluto_app/               # GPUI (`gpui-kit`) app entry, windows, chrome, custom editor/diff GPUI elements, Git View, IPC server
    └── pluto_cli/               # Bundled `pluto` CLI shim (`file:line:col`, `-n`, `-w`, `-`, `--diff`) over Unix domain socket
```

### Dependency Graph

```text
pluto_app
 ├── pluto_workspace ──► pluto_core, pluto_config, pluto_packs, pluto_lsp
 ├── pluto_git       ──► pluto_core
 ├── pluto_terminal  ──► pluto_config (libghostty-vt + portable-pty)
 ├── pluto_lsp       ──► pluto_core, pluto_packs
 ├── pluto_packs     ──► pluto_core, pluto_config
 └── pluto_config
pluto_cli (lightweight standalone binary communicating with pluto_app over Unix socket)
```

---

## 3. Core Subsystems

### 3.1 Document Core (`pluto_core`)

#### B-Tree Rope (`ropey`)
- **Storage**: Backed by `ropey::Rope` (UTF-8 B-tree of text chunks) providing O(log n) byte, char, UTF-16, and line indexing with O(1) copy-on-write `.clone()` snapshots for background tasks (Tree-sitter parsing, LSP sync, parallel search, Git diffing, saving) with zero lock contention on the UI thread.
- **Swap-Out Ready**: Wrapped behind Pluto's `TextBuffer` facade so a custom Rope can be dropped in later if profiling ever justifies it.

#### Editing, Multi-Cursor & Undo
- **SelectionSet**: Sorted, non-overlapping `Vec<Selection>` (`anchor`, `head`, `goal_column`). Edits apply bottom-to-top and merge overlapping selections automatically.
- **Undo/Redo**: Transaction-based history storing inverse edits + before/after `SelectionSet`. Time-window and edit-kind coalescing groups contiguous typing into single undo steps; multi-cursor edits undo atomically.
- **Editing, Clipboard, Mouse & Word Semantics**:
  - `Cmd+C` / `Cmd+X` with no selection is a no-op (strict macOS behavior).
  - Multi-cursor paste distributes 1-to-1 when pasted line count matches cursor count; otherwise pastes the full clipboard text at each cursor.
  - `Opt+Left/Right` stops at both `_` (underscores) and `camelCase` boundaries (subword navigation by default).
  - **Smart Tab / Backspace**: `Tab` indents multi-line selections (`Shift+Tab` outdents), advances active LSP snippet tab-stops, and inserts to the next tab stop; `Backspace` inside leading indentation smart-outdents to the previous tab stop.
  - **Mouse**: Single-click positions cursor, double-click selects subword, triple-click selects line, clicking/dragging gutter line numbers selects line(s), `Opt+Click` adds/removes cursor, `Opt+Drag` performs column/box selection, `Cmd+Click` triggers LSP Go to Definition (with underline highlight while hovering with `Cmd` held).
- **Keybinding Model**: Standard macOS text navigation (`Opt+Arrow`, `Cmd+Arrow`, Cocoa Emacs bindings like `Ctrl+A/E/K`) combined with Zed-style workspace & multi-cursor keybinds (`Cmd+D` add next occurrence, `Cmd+Shift+L` select all occurrences, `Cmd+P` file finder, `Cmd+Shift+P` command palette, `Cmd+B` sidebar, `Cmd+Shift+F` project search, `Cmd+K` chords, `Cmd+,` open `config.toml`). Pending keybind chords (`Cmd+K ...`) display a subtle indicator in the bottom status bar until the next key or `Esc` (no premature timeout).
- **Typing Ergonomics & Whitespace**:
  - Auto-closing brackets & quotes (with skip-over, pair backspace, and surround-selection).
  - Auto-detect indentation per file (tabs vs spaces, width), falling back to `pack.toml` then `config.toml`.
  - Trim trailing whitespace and ensure final newline on save (configurable).
- **Encoding, Line Endings & Guardrails**:
  - UTF-8 native storage; preserves each file's detected line ending (`LF` vs `CRLF`) on save.
  - Files with invalid UTF-8 open in a read-only lossy preview mode to prevent silent data corruption.
  - Configurable large-file guardrails (default: >10MB file size or >10,000-character lines) automatically disable Tree-sitter, LSP, and soft wrapping so huge/minified files stay instant.
- **Saving, External Changes & Hot Exit**:
  - **Auto-save on focus loss** is enabled by default (configurable in `config.toml`).
  - **External Disk Changes**: Silently auto-reloads when the buffer is clean (preserving cursor/scroll); if dirty, displays a non-blocking top banner (`"File changed on disk: [Reload] [Keep Mine]"`).
  - **Hot Exit** persists open windows, split/tab layouts, and any untitled or unsaved dirty buffers under `~/Library/Application Support/Pluto/session/` (session JSON + raw UTF-8 `.buf` snapshots, debounced every ~2s on edit and flushed on app resign/terminate), restoring them cleanly on next launch.

---

### 3.2 GPUI Metal Editor & Diff Viewport (`pluto_app`)

- **GPU Text Rendering**: Uses GPUI's native macOS Metal backend and CoreText text shaping (`Window::text_system().shape_line(...)`), rendering only visible lines (plus a small overscan buffer) at 120Hz ProMotion with optional OpenType ligatures (`ligatures = false` by default).
- **Smooth Pixel Scrolling & Margins**: Native trackpad pixel-level scrolling with macOS momentum/inertia (both vertical and horizontal when soft wrap is off), overscroll past the last line by **50% of viewport height**, and a **3-line vertical scrolloff** margin during keyboard navigation (all configurable in `config.toml`).
- **Soft Wrap & Code Folding**: Soft wrapping is off by default (`Opt+Z` to toggle) and can be overridden per language in `pack.toml` (e.g. `soft_wrap = true` for Markdown). Code folding collapses logical line ranges from Tree-sitter `folds.scm` via gutter chevrons, maintaining a fast display-row ↔ buffer-line map.
- **Unified Virtual Text**: The line layout pass supports both mid-line virtual text (toggleable LSP **inlay hints**) and end-of-line virtual text (**inline diagnostics** / Error Lens style), keeping cursor hit-testing and coordinate mapping exact.
- **Decorations, Cursors & Scrollbar Markers**:
  - Gutter with line numbers, Git diff bars (added/modified/deleted), and diagnostic indicators.
  - Diagnostic squiggles/underlines, matching bracket highlights, subtle vertical indent guides, optional vertical column rulers (`rulers = []` by default in `config.toml`), whitespace markers rendered on selection only (dots for spaces, arrows for tabs), and 2pt vertical multi-cursor carets with smooth blink and subtle animated cursor gliding (lerp) on jumps.
  - Thin scrollbar track with embedded markers for diagnostics, search hits, cursor positions, and Git hunks (**no minimap**).
- **IME & Accessibility**: Integrates with GPUI's `EntityInputHandler` for native macOS IME / marked text (accent picker, CJK) and `gpui-kit`'s AccessKit integration for macOS VoiceOver accessibility.

---

### 3.3 Declarative Language Packs (`pluto_packs`)

All language packs are **declared exclusively in the Pluto repository** under `resources/packs/<pack-id>/` and **embedded inside `Pluto.app`** at build time (no user-installed or external custom packs). Packs are **dormant by default**—Pluto does not download, compile, or launch anything for a pack until the user explicitly enables it inside the editor (or enables it in `config.toml`).

#### Embedded Pack Layout (in repo & `Pluto.app/Contents/Resources/packs/`)
```text
resources/packs/typescript/
├── pack.toml
└── queries/                     # Optional local fallback .scm files (only if no upstream URL)
```

#### Runtime Artifacts (created only when a pack is enabled)
```text
~/Library/Application Support/Pluto/
├── grammars/
│   └── libtree-sitter-typescript.dylib  # Compiled locally via clang on pack enable
├── queries/
│   └── typescript/                      # Downloaded .scm queries on pack enable
│       ├── highlights.scm
│       ├── indents.scm
│       ├── folds.scm
│       └── injections.scm
├── runtimes/                            # Managed runtimes (node/npm, go, cargo, uv) installed only if missing from $PATH
│   └── node/
└── lsp/
    └── typescript/                      # Auto-downloaded LSP/formatter binaries (only when not on $PATH)
```

#### Embedded v1.0 Language Pack Catalog (`resources/packs/`)
All 18 packs ship dormant until enabled:
- **Swift**: `sourcekit-lsp` (`xcrun`), `swift-format`
- **Rust**: `rust-analyzer`, `rustfmt`
- **TypeScript / JavaScript / TSX**: `tsgo` + `oxlint` (multi-LSP), `oxfmt`
- **Python**: `ty` + `ruff` (multi-LSP & formatter)
- **Go**: `gopls`, `gofmt`
- **C / C++**: `clangd`, `clang-format`
- **JSON / YAML / TOML / Markdown** (`soft_wrap = true` for Markdown)
- **HTML / CSS / Bash / Zig / Lua**

#### Pack Activation UX
- When opening a file whose embedded pack is dormant, Pluto displays a subtle, non-blocking banner at the top of the editor: `"Enable <Language> pack? [Enable] [Don't ask again]"`.
- Users can also enable/disable any embedded pack anytime via the Command Palette or `config.toml`.

#### Declarative `pack.toml` Schema (Example)
```toml
[pack]
id = "typescript"
name = "TypeScript"
version = "0.1.0"

[language]
extensions = ["ts", "tsx", "mts", "cts"]
filenames = []
line_comment = "//"
block_comment = ["/*", "*/"]
tab_size = 2
soft_wrap = false                    # Optional per-language override (e.g. true for markdown)
brackets = [["{", "}"], ["(", ")"], ["[", "]"]]

[treesitter]
repository = "https://github.com/tree-sitter/tree-sitter-typescript"
rev = "v0.23.2"
subpath = "typescript"               # Optional subdirectory for monorepo grammars
symbol = "tree_sitter_typescript"

[treesitter.queries]
# Fetched when the pack is enabled/built and cached under Application Support.
# Local files in resources/packs/<id>/queries/*.scm are only needed when no suitable upstream URL exists.
highlights = "https://raw.githubusercontent.com/nvim-treesitter/nvim-treesitter/<rev>/queries/typescript/highlights.scm"
indents = "https://raw.githubusercontent.com/nvim-treesitter/nvim-treesitter/<rev>/queries/typescript/indents.scm"
folds = "https://raw.githubusercontent.com/nvim-treesitter/nvim-treesitter/<rev>/queries/typescript/folds.scm"
injections = "https://raw.githubusercontent.com/nvim-treesitter/nvim-treesitter/<rev>/queries/typescript/injections.scm"

# Multiple LSP servers per language are supported ([[lsp]])
[[lsp]]
name = "tsgo"
binary = "tsgo"
args = ["--lsp", "--stdio"]
root_markers = ["tsconfig.json", "package.json", ".git"]

[lsp.install]
strategy = "npm"                     # Priority: $PATH > github-release > cargo/go/uv/pip/npm
package = "@typescript/native-preview"

[[lsp]]
name = "oxlint"
binary = "oxlint"
args = ["--lsp"]
root_markers = ["package.json", ".git"]

[lsp.install]
strategy = "npm"
package = "oxlint"

[formatter]                          # Optional external CLI formatter override (otherwise uses LSP)
command = "oxfmt"
args = ["--stdin-filepath", "$FILE"]
stdin = true

[formatter.install]
strategy = "npm"
package = "oxfmt"
```

#### Pack Enable / Build Pipeline (On Enable)
- When a user enables a pack in Pluto (or when its `rev`/URLs change after an app update), `pluto_packs` runs the pack build pipeline asynchronously:
  1. **Tree-sitter Grammar**: Fetches the grammar source at `rev` and compiles `src/parser.c` (plus optional `src/scanner.c` / `src/scanner.cc`) using `/usr/bin/clang -shared -O2 -fPIC` into `~/Library/Application Support/Pluto/grammars/libtree-sitter-<id>.dylib`, then loads it dynamically via `libloading` (`dlopen` + `dlsym`) into `tree_sitter::Language`.
  2. **Queries & Injections**: Downloads the `.scm` files declared in `[treesitter.queries]` (`highlights`, `indents`, `folds`, `injections`) into `~/Library/Application Support/Pluto/queries/<id>/`. Packs with upstream URLs only ship `pack.toml` in-repo (zero query duplication); local `resources/packs/<id>/queries/*.scm` files are used as fallback only when no suitable upstream URL exists. Language injections (`injections.scm`) automatically highlight embedded languages (e.g., JS/CSS in HTML, fenced code blocks in Markdown) whenever the injected language's pack is enabled.
  3. **LSP & Formatter Tools**: Resolves `$PATH` first, otherwise installs into `~/Library/Application Support/Pluto/lsp/<id>/`.
- To cleanly consume `nvim-treesitter` queries, the query loader resolves `; inherits: <lang>` directives and maps standard `@capture.name` scopes (gracefully handling or ignoring Neovim-specific predicates like `#lua-match?` / `#set!`).
- **Automatic Background Updates**: When an embedded `pack.toml` bumps its Tree-sitter `rev` or query URLs in a newer Pluto build, enabled packs auto-rebuild silently in the background on launch—keeping the previous cached `.dylib` and queries active until the new build succeeds, with progress shown in the titlebar activity spinner.
- Disabling a pack deactivates it (with an option to clean up its cached `.dylib`, queries, and LSP binary).
- No arbitrary executable plugin code runs inside Pluto—only Tree-sitter's C parser and declarative `.scm` queries.

---

### 3.4 LSP & Dual-Layer Highlighting (`pluto_lsp`)

#### Server Management, Multi-LSP & Managed Runtimes
- **Multi-LSP per Language**: Languages can attach multiple concurrent LSP servers (e.g. `tsgo` + `oxlint` for TypeScript, `ty` + `ruff` for Python). For single-winner capabilities (`semanticTokens`, `formatting`, `rename`, `definition`), the first server in `[[lsp]]` declaration order that advertises the capability wins; multi-source capabilities (`diagnostics`, `codeAction`, `completion`, `hover`) merge results across all attached servers.
- **Monorepo-Aware Instances**: Pluto spawns one LSP server per `(server, nearest root_marker directory)` rather than a single server per workspace, so multi-language and nested-package monorepos work naturally.
- **Binary Resolution Order (`$PATH`-First)**:
  1. Explicit user override in `config.toml`
  2. Existing binary on user's `$PATH` (always preferred over installing an external copy)
  3. Managed binary installed under `~/Library/Application Support/Pluto/lsp/<pack-id>/`
- **Install Strategy Priority**: `path-only` > `github-release` > package managers (`cargo`, `go`, `uv`, `pip`, `npm`). If a required external runtime (`node`/`npm`, `go`, `cargo`, `uv`) is not found on `$PATH`, Pluto automatically downloads and manages its own isolated runtime under `~/Library/Application Support/Pluto/runtimes/<runtime>/` (Zed-style).
- **Formatting**: Uses LSP `textDocument/formatting` by default, with optional external CLI formatter overrides declared in `pack.toml` (`[formatter]`) or overridden per-language in `config.toml` (e.g. `oxfmt`, `ruff`, `rustfmt`, `swift-format`).

#### Dual-Layer Highlighting Pipeline
1. **Layer 1 (Instant — Tree-sitter)**: Runs incrementally on every keystroke using the latest `ropey::Rope` snapshot. Guarantees zero-flicker syntax highlighting on file open and during rapid edits.
2. **Layer 2 (Semantic — LSP `textDocument/semanticTokens`)**: Requested asynchronously (full + delta updates) from the attached language server. Semantic token spans override Tree-sitter scopes for the same byte ranges, falling back seamlessly to Tree-sitter whenever no server is attached or tokens are stale.

#### LSP Capabilities (`tokio` + `lsp-types`)
- `textDocument/didOpen`, `didChange` (incremental UTF-16 ranges), `didSave`, `didClose`
- `textDocument/semanticTokens/full` & `full/delta`
- `textDocument/publishDiagnostics` (squiggles + gutter icons + scrollbar markers + hover popover + bottom Diagnostics drawer + inline end-of-line virtual text)
- `textDocument/inlayHint` (toggleable mid-line virtual text for parameter names and inferred types)
- `textDocument/completion` (auto-triggered on typing + `Ctrl+Space` manual trigger, fuzzy filtering via `nucleo-matcher`, side documentation preview, and full LSP snippet tab-stop jumping `$1`, `$2`, `${1:default}` via `Tab`/`Shift+Tab`)
- `textDocument/signatureHelp` (floating parameter-hints popup while typing function arguments, highlighting the active parameter)
- `textDocument/hover` (floating Markdown popover with syntax-highlighted code blocks on ~300ms mouse dwell or `Cmd+K Cmd+I`)
- `textDocument/definition` & `references` (`Cmd+Click` / `F12`, showing a floating peek/picker overlay when multiple targets are returned)
- `textDocument/rename` (`F2` inline floating rename input box right over the symbol, applying `WorkspaceEdit` across both open and closed workspace files)
- `textDocument/codeAction` (`Cmd+.`) & `textDocument/formatting` (format on save)
- **Progress & Server Controls**: Pack build progress and LSP `$/progress` indexing appear in the unified titlebar activity spinner; restarting/stopping servers and viewing LSP logs are accessed via the Command Palette (keeping the bottom status bar purely informational).

---

### 3.5 Workspace UI & Integrations (`pluto_workspace`, `pluto_git`, `pluto_terminal`, `pluto_app`)

- **Window Chrome, Status Bar, Empty State & Multi-Window**: Built on **GPUI (`gpui-kit`)** with a Zed-style unified GPU titlebar (macOS traffic lights, `<filename> — <workspace>` title, `Code | Git` mode switch, activity spinner), subtle macOS window vibrancy (`WindowBackgroundAppearance::Blurred`) in the sidebar, a slim informational bottom status bar (Git branch + diagnostics count on the left; `Ln:Col`, indentation, `LF`/`CRLF`, and language/LSP status on the right), and one workspace/folder per window. When no folder or tab is open, displays a clean minimal empty state (centered muted Pluto emblem, `Cmd+O` / `Cmd+P` / `Cmd+Shift+P` hints, and Recent Projects list). Full native macOS menu bar (`Pluto`, `File`, `Edit`, `Selection`, `View`, `Go`, `Git`, `Terminal`, `Window`, `Help`) with `Cmd+,` opening `~/.config/pluto/config.toml` directly in Pluto.
- **Zoom (`Cmd+=` / `Cmd+-` / `Cmd+0`)**: Ephemeral per-session font zoom scaling both the editor viewport and the embedded Ghostty terminal (does not rewrite `config.toml`; `Cmd+0` resets to `config.toml`).
- **Image & Binary Files**: Images (`.png`, `.jpg`, `.svg`, `.webp`, `.icns`) open in a GPUI image preview tab (checkerboard transparency, dimensions, zoom); other binary files show a clean `"Binary file (size) — Open in Default App"` placeholder with a read-only **hex viewer** toggle.
- **Tabs, Breadcrumbs & Split Panes**: Recursive horizontal/vertical split-pane tree (`gpui-kit` dock/split primitives). Single-clicking a file in the sidebar opens a transient preview tab (italic title, replaced by the next single-click); double-clicking or editing promotes it to a permanent tab. Tabs support drag-to-reorder and dragging into new splits. Closing the active tab focuses the most-recently-used (MRU) tab; closing the last tab in a split automatically collapses the empty split pane. Each editor pane displays a subtle top breadcrumb bar showing the file path and enclosing symbol.
- **Symbol & Line Navigation**: Go to Symbol in File (`Cmd+Shift+O`, LSP `documentSymbol` with Tree-sitter fallback), Go to Symbol in Workspace (`Cmd+T`, LSP `workspace/symbol`), and Go to Line:Column (`Ctrl+G`, plus `:line` syntax inside `Cmd+P`).
- **CLI Launcher (`pluto`)**: Bundled `pluto` Rust CLI binary inside `Pluto.app/Contents/MacOS/pluto` (symlinked to `/usr/local/bin/pluto` via `make install`) communicating with the running app over a Unix domain socket. Supports `file:line:col` navigation, directory opening, `-n`/`--new-window`, `-w`/`--wait` (blocks until closed so `EDITOR="pluto -w"` works), `-` (read stdin into an untitled buffer), and `--diff <fileA> <fileB>` (opens two files side-by-side in Pluto's GPUI diff viewer).
- **In-Buffer Find & Replace (`Cmd+F` / `Cmd+Opt+F`)**: Floating overlay bar in the top-right of the active editor pane (Zed/VS Code style) with match counter, regex/case/whole-word/in-selection toggles, and live scrollbar match markers.
- **File Explorer Sidebar (`Cmd+B`)**: Backed by debounced `notify` (macOS FSEvents, ~100ms) directory watching (skipping circular symlinks, rendering symlinks with a subtle badge); shows dotfiles and `.gitignore`-d entries dimmed (hiding `.git` and `.DS_Store`), with full file management (new file/folder, inline rename, drag-and-drop move, move to Trash via `Cmd+Backspace`, Reveal in Finder, Copy Path / Relative Path).
- **Fuzzy File Finder (`Cmd+P`) & Command Palette (`Cmd+Shift+P`)**: Floating modal overlay backed by `nucleo-matcher` on a background thread; excludes `.gitignore`-d files by default with a quick toggle.
- **Project Search & Replace (`Cmd+Shift+F`)**: Opens as a dedicated editor tab (Zed-style) backed by `ignore` (parallel `.gitignore`-aware walker) + `regex`, literal/regex/case/whole-word & glob filters, multi-line match previews, and batch replace across open buffers and disk files (no external `rg` dependency required).
- **Bottom Drawer (Ghostty Terminal & Diagnostics)**: Collapsible bottom drawer (`Cmd+J` / ``Ctrl+` `` for Terminal, `Cmd+Shift+M` for Diagnostics) that can be full-screened (`Shift+Esc`, Zed-style). The Terminal tab uses `libghostty-vt` (preferring a crate with prebuilt macOS `arm64` binaries so `zig` isn't required unless compiling from source) + `portable-pty` rendered directly in GPUI at 120Hz with multiple terminal tabs, appearance/font/zoom sync, and launches the user's login shell (`$SHELL -l`) in the active workspace root with `TERM_PROGRAM=pluto`.
- **Git Integration (Ambient + Dedicated Lazygit-Style Git View)**:
  - Backed asynchronously by the system `git` CLI (respecting `.gitconfig`, SSH keys, and GPG signing with zero C dependencies).
  - **In Editor View (Ambient)**: Branch indicator in status bar, file explorer status badges, live gutter diff hunks + scrollbar markers, and inline hunk preview/stage/revert popover.
  - **Dedicated Git View (`Cmd+Shift+G` or titlebar mode switch `Code` | `Git`)**: A full-window, separate Lazygit-inspired multi-pane view keeping the code editor uncluttered:
    - *Left stacked panes* (focusable via `1–5` / `Tab`, sub-tabs via `[` / `]`):
      1. **Status**: Current repo, branch, ahead/behind, and active rebase/merge state banner (`Continue` / `Abort`).
      2. **Files** (*Files* / *Submodules*): Staged, unstaged, and untracked files, plus an **always-visible docked Commit box** (subject line with 50/72-char ruler, multiline description, Amend/Sign-off toggles, `Cmd+Enter` to commit, `c` to focus).
      3. **Branches** (*Local* / *Remotes* / *Tags* / *Worktrees*): Checkout, create, merge, rebase, pull/push, and worktree management.
      4. **Commits** (*Commits* / *Reflog*): Commit log with full Lazygit-style interactive rebase (squash, fixup, reword, drop, reorder commits up/down via `GIT_SEQUENCE_EDITOR`, cherry-pick, revert, reset soft/mixed/hard) and **reflog-backed Git Undo / Redo** (`z` / `Cmd+Z`).
      5. **Stash**: Apply, pop, drop, and inspect stashes.
    - *Right main pane (Diff & Conflict Inspector)*:
      - Powered by Pluto's GPUI + Tree-sitter renderer using `git diff --histogram` plus `similar` for word-level intra-line highlights; shows **Side-by-Side split diff by default** with a one-key toggle to **Unified diff**.
      - Supports hunk-level and line-level staging, unstaging, and discarding (`Space` / `d`).
      - **Inline Conflict Resolver**: For conflicted files, highlights conflict blocks with one-click / single-key **Accept Current**, **Accept Incoming**, **Accept Both**, or **Edit Manually in Code View**.
    - *Controls*: Lazygit-style single-key actions when not typing in the commit box (`Space` stage/unstage, `a` stage all, `c` focus commit box, `d` discard, `p` pull, `P` push, `s` squash, `r` reword, `z`/`Cmd+Z` undo, `1–5` panes, `[`/`]` sub-tabs, arrow keys to navigate), all customizable in `keymap.toml` under `[GitView]`, alongside native mouse & context-menu support.

---

### 3.6 Configuration & Appearance (`pluto_config`)

- **Paths & Hierarchy**:
  - `~/.config/pluto/config.toml` — global editor settings (font, size, line height, tab width, rulers, enabled packs list, format-on-save, LSP overrides)
  - `~/.config/pluto/keymap.toml` — Zed-style context tables (`[Global]`, `[Editor]`, `[Sidebar]`, `[Terminal]`, `[Palette]`, `[GitView]`), mapping key strings/chords to action identifiers (e.g. `"cmd-k cmd-right" = "pane::split_right"`, `"cmd-p" = "workspace::open_file_finder"`)
  - **`.pluto/config.toml`** — optional per-workspace config overrides layered on top of global `config.toml`
- **Bootstrapping**: `~/.config/pluto/` is left untouched on first launch until the user opens Settings (`Cmd+,`), edits keymaps, or enables a pack—at which point Pluto writes cleanly commented default `config.toml` / `keymap.toml` files.
- **TOML Parsing**: Powered by `toml` + `serde`.
- **Defaults**: Ships with **SF Mono 13pt**, line height **1.45**, `ligatures = false`, `soft_wrap = false`, `auto_save = "on_focus_loss"`, `trim_trailing_whitespace = true`, `ensure_final_newline = true`.
- **Syntax Highlighting Palette & Appearance**:
  - Uses built-in **Xcode Default Light** and **Xcode Default Dark** syntax highlighting palettes (no custom theme config or theme files).
  - Syntax colors map directly to hierarchical Tree-sitter/`nvim-treesitter` capture keys (e.g., `@function.call` falls back to `@function`, `@keyword.return` falls back to `@keyword`). LSP semantic token types/modifiers map onto the exact same capture hierarchy so highlighting stays unified.
- **Live Reload**: `notify` (FSEvents) watches `config.toml` and `keymap.toml` and pushes updated immutable snapshots to all open windows immediately.
- **Logging & Diagnostics**: Structured `tracing` logs written to `~/Library/Logs/Pluto/pluto.log` (LSP stderr, `clang` grammar builds, Git CLI errors, pack downloads) plus an in-memory ring buffer viewable via Command Palette (`View Pluto Logs` / `View LSP Logs`).
- **Appearance Switching**: Observes macOS system appearance via GPUI (`WindowAppearance`) to automatically switch between Xcode Default Light and Xcode Default Dark.

---

## 4. v1.0 Full Build & Verification Scope

Pluto v1.0 is built as a complete, cohesive system in a single end-to-end delivery:

### Core & Infrastructure
- [ ] Cargo workspace (`Cargo.toml` + committed `Cargo.lock`, `0BSD` `LICENSE`, `CFBundleIdentifier` `dev.zerolimits.pluto`, targeting `aarch64-apple-darwin` / macOS 27.0+ with `gpui-kit`, `ropey`, `tree-sitter`, `libghostty-vt`, `portable-pty`, `toml`, `serde`, `ignore`, `nucleo-matcher`, `similar`, `notify`, `lsp-types`, `tokio`, `tracing`)
- [ ] `Makefile` (`make build`, `make test`, `make app`, `make install`) generating programmatic CoreGraphics/SVG `AppIcon.icns` at build time (minimalist macOS squircle, deep cosmic indigo/slate gradient, stylized Pluto planet + tilted orbit ring), assembling ad-hoc signed `build/Pluto.app` with UTI "Open With Pluto" associations, and installing to `/Applications/Pluto.app` + `/usr/local/bin/pluto`, plus `.github/workflows/ci.yml` (`cargo test` & `cargo clippy` on `macos-latest`)
- [ ] `pluto_core`: `TextBuffer` over `ropey`, `SelectionSet`, multi-cursor editing, undo/redo, auto-closing pairs, indentation detection, LF/CRLF preservation, lossy non-UTF-8 preview, large-file guardrails, Hot Exit
- [ ] `pluto_config`: `toml`/`serde` config & `.pluto/config.toml` layering (SF Mono 13pt / 1.45 defaults), `keymap.toml` (including `[GitView]`), built-in Xcode Default Light & Dark hierarchical `@capture` syntax palettes, live reload, automatic macOS light/dark appearance switching

### Rendering & Editor UX
- [ ] `pluto_app` (Editor & Diff GPUI elements): 120Hz GPUI Metal + CoreText line shaping, smooth pixel scrolling with momentum, soft wrap (`Opt+Z` + per-language override), code folding (`folds.scm`), unified virtual text (inlay hints + end-of-line diagnostics), matching brackets, indent guides, rulers, selection whitespace markers, animated cursor gliding, scrollbar markers (no minimap), IME (`EntityInputHandler`) & AccessKit
- [ ] `pluto_app` (Workspace Chrome): Multi-window `gpui-kit` shell (unified titlebar with `Code | Git` toggle & activity spinner, blurred macOS sidebar, slim bottom status bar, top editor breadcrumb bar), tabs (preview/permanent, MRU close, drag-to-reorder/split), recursive splits, floating `Cmd+F` Find & Replace, Hot Exit + auto-save on focus loss, external disk change auto-reload / conflict banner, image & hex viewer, bundled `pluto_cli` over Unix socket IPC

### Embedded Packs, Tree-sitter & Multi-LSP
- [ ] `pluto_packs`: Embedded catalog of all 18 v1.0 language packs in `resources/packs/` (Swift, Rust, TypeScript/JS/TSX, Python, Go, C/C++, JSON, YAML, TOML, Markdown, HTML, CSS, Bash, Zig, Lua) — dormant by default with non-blocking enable banner
- [ ] On-enable pack build pipeline: `clang` local Tree-sitter grammar compile → `.dylib` + `libloading`, pinned `nvim-treesitter` query & injection fetch with local fallback + `; inherits:` resolution
- [ ] `pluto_lsp`: Multi-LSP per language (`[[lsp]]`), monorepo `(server, nearest root_marker)` scoping, `$PATH`-first > `github-release` > managed runtimes (`cargo`/`go`/`uv`/`pip`/`npm`), JSON-RPC transport, dual-layer semantic tokens + Tree-sitter fallback, diagnostics (squiggles + gutter + scrollbar + hover + Diagnostics drawer + inline virtual text), completions + snippet tab-stops, signature help, hover, go-to-definition/references/rename, code actions, inlay hints, LSP + external CLI formatting

### Workspace, Git View & Ghostty Terminal
- [ ] `pluto_workspace`: File explorer sidebar (`Cmd+B`) with full CRUD & `notify` FSEvents, `nucleo-matcher` fuzzy file finder (`Cmd+P`), command palette (`Cmd+Shift+P`), symbol & line nav (`Cmd+Shift+O`, `Cmd+T`, `Ctrl+G`), `ignore`-backed parallel Project Search & Replace tab (`Cmd+Shift+F`)
- [ ] `pluto_terminal`: Bottom drawer (`Cmd+J` / ``Ctrl+` `` Terminal, `Cmd+Shift+M` Diagnostics, `Shift+Esc` full-screen) powered by `libghostty-vt` + `portable-pty` rendered in GPUI with multiple tabs & appearance/zoom sync
- [ ] `pluto_git`: Ambient Git cues in Editor View + dedicated Lazygit-style **Git View** (`Cmd+Shift+G` / titlebar `Code | Git` toggle): stacked Status / Files (Files, Submodules + docked Commit box) / Branches (Local, Remotes, Tags, Worktrees) / Commits (Commits, Reflog + interactive rebase + reflog undo/redo) / Stash panes + GPUI/Tree-sitter side-by-side/unified diff inspector with hunk/line staging and inline conflict resolver

### Verification (`make test` & `make app`)
- [ ] Comprehensive `cargo test` suites covering Rope/multi-cursor/undo invariants, TOML config & capture scope fallback, pack manifest/query `; inherits:` resolution, LSP JSON-RPC/UTF-16/semantic-token decoding, parallel search & fuzzy scoring, Git CLI porcelain/diff/rebase parsing, and Hot Exit persistence
- [ ] Clean release build (`make app`) verifying `Pluto.app` bundle structure, `pluto` CLI shim, and launch smoke test
