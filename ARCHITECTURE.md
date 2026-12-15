# Pluto — Architecture & Roadmap

Pluto is a fast, minimal, macOS-native code editor built with **Swift, SwiftUI, AppKit, Metal, and CoreText**. It aims for Sublime/Zed-class responsiveness and authentic macOS 27 Liquid Glass ergonomics, with **all language support defined as declarative-only TOML packs**—declared in the Pluto repo and embedded in the app bundle, staying dormant (installing nothing) until explicitly enabled inside the editor.

---

## 1. Design Decisions Summary

| Area | Decision |
| --- | --- |
| **Platform** | macOS 27.0+ only (`arm64-apple-macosx27.2`, Swift 6.4+, SwiftUI + AppKit, Metal, CoreText, native Liquid Glass window/menu/IME conventions) |
| **Stack** | SwiftUI chrome (`NavigationSplitView`, toolbar, tabs, overlays, Git View panes) + custom AppKit/Metal/CoreText viewports (`NSViewRepresentable`) + AppKit `NSWindow`/`NSEvent` keybind router |
| **Dependencies** | Minimal SwiftPM dependencies: in-repo TOML parser & core libraries, with only `tree-sitter` and Ghostty (`libghostty`) as SwiftPM dependencies |
| **Build & Packaging** | Swift Package Manager (`Package.swift`) + `Makefile` (`make build`, `make test`, `make app`, `make install` → `/Applications/Pluto.app` + `pluto` CLI symlink, UTI "Open With Pluto", programmatic `AppIcon.icns`, ad-hoc signing) |
| **Visual Chrome** | Native macOS 27 Liquid Glass window chrome (SwiftUI `NavigationSplitView` floating sidebar + `.toolbar` capsules) + slim bottom status bar (Zed/VS Code style) + subtle top editor breadcrumb bar |
| **Document Model** | B-tree Rope (UTF-8 chunks with byte, UTF-16, and line metrics; CoW snapshots) |
| **Editing & Keybinds** | Standard macOS editing + multi-cursor + Zed-style keybinds (no modal Vim mode); hardcoded SF Mono (13pt, 1.45 line height default) |
| **Syntax & Intelligence** | Multi-LSP per language (`[[lsp]]`) with LSP semantic tokens + Tree-sitter fallback; `$PATH`-first resolution > `github-release` > managed runtimes (`cargo`/`go`/`uv`/`pip`/`npm`) |
| **Extensibility** | Declarative-only TOML language packs declared in-repo & embedded in `Pluto.app` (no external/user packs), dormant until enabled in-editor; on enable, fetches & builds Tree-sitter C grammars via `clang`, downloads pinned queries (e.g. `nvim-treesitter`) with local fallback, and installs LSP/formatter tools if not on `$PATH` |
| **Multi-Window & CLI** | One workspace/folder per window + bundled `pluto` CLI shim talking to running app via Unix socket IPC |
| **Viewport & Layout** | Smooth pixel-level trackpad scrolling with inertia, code folding (`folds.scm`), soft wrap off by default (per-language `pack.toml` override), unified virtual text (inlay hints + end-of-line diagnostics), scrollbar markers (no minimap) |
| **Persistence & Files** | Auto-save on focus loss by default + Hot Exit; UTF-8 native (LF/CRLF preserved), read-only lossy preview for invalid UTF-8, large-file guardrails |
| **Workspace UI** | File explorer sidebar (`Cmd+B`), tabs & split panes, fuzzy file finder (`Cmd+P`), command palette (`Cmd+Shift+P`), symbol nav (`Cmd+Shift+O`, `Cmd+T`, `Ctrl+G`), pure Swift parallel project search & replace tab (`Cmd+Shift+F`), bottom drawer for Ghostty terminal (`Cmd+J` / ``Ctrl+` ``) & Diagnostics (`Shift+Esc` full-screen), dedicated Lazygit-style Git View (`Cmd+Shift+G`) |
| **Config & Appearance** | `~/.config/pluto/config.toml` & `keymap.toml` with live reload; built-in **Xcode Default Light & Dark** syntax palettes (no theme config), automatically following macOS light/dark appearance |

---

## 2. Module & Package Architecture

Pluto is organized as a single SwiftPM workspace with cleanly separated library targets so core subsystems can be unit-tested headlessly (`swift test`) without launching AppKit.

```text
pluto/
├── Package.swift
├── Makefile                     # Compiles .metal -> default.metallib & bundles Pluto.app
├── scripts/
│   └── bundle.sh                # Assembles Pluto.app (Info.plist, icon, metallib, embedded packs, dylibs)
├── Resources/
│   ├── Info.plist
│   ├── Shaders/                 # .metal shader sources
│   ├── Defaults/                # Default config.toml, keymap.toml
│   └── Packs/                   # Embedded declarative language packs (dormant until enabled)
└── Sources/
    ├── PlutoCore/               # Rope, selections, multi-cursor, edit ops, undo/redo
    ├── PlutoConfig/             # In-repo TOML parser, config/keymap models, Xcode Light/Dark palettes + live-reload watcher
    ├── PlutoPacks/              # Declarative pack loader, clang Tree-sitter builder, queries (uses tree-sitter SwiftPM dep)
    ├── PlutoLSP/                # JSON-RPC client, LSP server installer/manager, semantic tokens, formatters
    ├── PlutoRenderer/           # CoreText shaper, Metal glyph atlas, render passes, scrollbar markers
    ├── PlutoWorkspace/          # Project model, file watcher, fuzzy finder, search, Git, Ghostty SwiftPM bridge
    └── PlutoApp/                # SwiftUI chrome (NavigationSplitView, toolbar, overlays, Git View), AppKit NSWindow/NSEvent keybind router, NSViewRepresentable Metal/Ghostty bridges
```

### Dependency Graph

```text
PlutoApp
 ├── PlutoWorkspace ──► PlutoCore, PlutoConfig, PlutoPacks, PlutoLSP
 ├── PlutoRenderer  ──► PlutoCore, PlutoConfig
 ├── PlutoLSP       ──► PlutoCore, PlutoPacks
 ├── PlutoPacks     ──► PlutoCore, PlutoConfig
 └── PlutoConfig
```

---

## 3. Core Subsystems

### 3.1 Document Core (`PlutoCore`)

#### B-Tree Rope
- **Storage**: UTF-8 byte chunks (e.g. 512B–1KB leaf nodes) inside a B-tree (branching factor 8–16).
- **Node Summary Metrics**: Every internal and leaf node caches a `TextSummary`:
  - `bytes: Int` (UTF-8 byte length)
  - `utf16: Int` (UTF-16 code units, for O(log n) LSP & `NSTextInputClient` conversion)
  - `lines: Int` (newline count)
  - `longestLineBytes: Int` (for horizontal scroll bounds without scanning the whole file)
- **Copy-on-Write Snapshots**: Structural sharing via Swift `class` nodes + `isKnownUniquelyReferenced` lets the editor hand immutable `RopeSnapshot` values to background tasks (Tree-sitter parsing, LSP sync, project search, Git diffing, saving) with O(1) cost and zero lock contention on the main thread.

#### Editing, Multi-Cursor & Undo
- **SelectionSet**: Sorted, non-overlapping array of `Selection(anchor: Int, head: Int, goalColumn: Int?)`. Edits apply bottom-to-top (or with cumulative offset deltas) and merge overlapping selections automatically.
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

### 3.2 Metal + CoreText Renderer (`PlutoRenderer`)

#### Text Shaping, Layout & Scrolling
- **CoreText Shaping**: Only visible lines (plus a small overscan buffer) are shaped into `CTLine` instances using hardcoded **SF Mono** (at the configured font size), fallback cascade, and optional OpenType ligatures (`ligatures = false` by default, configurable in `config.toml`).
- **Smooth Pixel Scrolling & Margins**: Native trackpad pixel-level scrolling with macOS momentum/inertia (both vertical and horizontal when soft wrap is off), overscroll past the last line by **50% of viewport height**, and a **3-line vertical scrolloff** margin during keyboard navigation (all configurable in `config.toml`).
- **Soft Wrap & Code Folding**: Soft wrapping is off by default (`Opt+Z` to toggle) and can be overridden per language in `pack.toml` (e.g. `soft_wrap = true` for Markdown). Code folding collapses logical line ranges from Tree-sitter `folds.scm` via gutter chevrons, maintaining a fast display-row ↔ buffer-line map.
- **Unified Virtual Text**: The line layout pass supports both mid-line virtual text (toggleable LSP **inlay hints**) and end-of-line virtual text (**inline diagnostics** / Error Lens style), keeping cursor hit-testing and coordinate mapping exact.
- **Line Cache**: LRU cache keyed by `(lineHash, highlightEpoch, virtualTextEpoch, fontVersion)` avoids re-shaping unchanged lines during scrolling or cursor blinks.

#### Glyph Atlas & Metal Pipeline
- **Glyph Atlas**: Shelf-packed `MTLTexture` (`.r8Unorm` grayscale mask for monochrome text + `.bgra8Unorm` color atlas for Apple Color Emoji). Glyphs are rasterized via `CGContext` at the display's native backing scale (`2x` Retina) and uploaded lazily.
- **Instanced Render Passes** (per frame, driven by `CADisplayLink` / `CVDisplayLink` for 120Hz ProMotion):
  1. **Backgrounds & Highlights**: Editor background, active line highlight, selection rectangles, bracket match highlights, search match highlights.
  2. **Gutter**: Line numbers, Git diff bars (added/modified/deleted), diagnostic indicators.
  3. **Glyphs**: Single instanced draw call for monochrome glyphs + secondary pass for color emoji.
  4. **Decorations & Cursors**: Diagnostic squiggles/underlines, matching bracket highlights, subtle vertical indent guides, optional vertical column rulers (`rulers = []` by default in `config.toml`), whitespace markers rendered on selection only (dots for spaces, arrows for tabs), and 2pt vertical multi-cursor carets with smooth blink and subtle animated cursor gliding (lerp) on jumps.
  5. **Scrollbar Overlay**: Thin native-feel scrollbar track with embedded markers for diagnostics, search hits, cursor positions, and Git hunks (no minimap).
- **IME, Cocoa Input & Accessibility**: The editor `NSView` conforms to `NSTextInputClient` (mapping UTF-16 `NSRange` queries to the Rope in O(log n) and rendering marked text inline with an underline decoration) and `NSAccessibility` (`AXTextArea` role, `value`, `selectedText`, `selectedTextRange`) for macOS VoiceOver compatibility.

---

### 3.3 Declarative Language Packs (`PlutoPacks`)

All language packs are **declared exclusively in the Pluto repository** under `Resources/Packs/<pack-id>/` and **embedded inside `Pluto.app`** at build time (no user-installed or external custom packs). Packs are **dormant by default**—Pluto does not download, compile, or launch anything for a pack until the user explicitly enables it inside the editor (or enables it in `config.toml`).

#### Embedded Pack Layout (in repo & `Pluto.app/Contents/Resources/Packs/`)
```text
Resources/Packs/rust/
├── pack.toml
└── queries/                     # Optional local fallback / override .scm files
    └── highlights.scm
```

#### Runtime Artifacts (created only when a pack is enabled)
```text
~/Library/Application Support/Pluto/
├── grammars/
│   └── libtree-sitter-rust.dylib    # Compiled locally via clang on pack enable
├── queries/
│   └── rust/                        # Downloaded .scm queries on pack enable
│       ├── highlights.scm
│       ├── indents.scm
│       └── folds.scm
├── runtimes/                        # Managed runtimes (node/npm, go, cargo, uv) installed only if missing from $PATH
│   └── node/
└── lsp/
    └── rust/                        # Auto-downloaded LSP/formatter binaries (only when not on $PATH)
```

#### Embedded v1.0 Language Pack Catalog (`Resources/Packs/`)
All packs ship dormant until enabled:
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
# Local files in Resources/Packs/<id>/queries/*.scm are only needed when no suitable upstream URL exists.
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
- When a user enables a pack in Pluto (or when its `rev`/URLs change after an app update), `PlutoPacks` runs the pack build pipeline asynchronously:
  1. **Tree-sitter Grammar**: Fetches the grammar source at `rev` and compiles `src/parser.c` (plus optional `src/scanner.c` / `src/scanner.cc`) using `/usr/bin/clang -shared -O2 -fPIC` into `~/Library/Application Support/Pluto/grammars/libtree-sitter-<id>.dylib`, then loads it via `dlopen` + `dlsym`.
  2. **Queries & Injections**: Downloads the `.scm` files declared in `[treesitter.queries]` (`highlights`, `indents`, `folds`, `injections`) into `~/Library/Application Support/Pluto/queries/<id>/`. Packs with upstream URLs only ship `pack.toml` in-repo (zero query duplication); local `Resources/Packs/<id>/queries/*.scm` files are used as fallback only when no suitable upstream URL exists. Language injections (`injections.scm`) automatically highlight embedded languages (e.g., JS/CSS in HTML, fenced code blocks in Markdown) whenever the injected language's pack is enabled.
  3. **LSP Server**: Installs the language server per `[lsp.install]` into `~/Library/Application Support/Pluto/lsp/<id>/`.
- To cleanly consume `nvim-treesitter` queries, the query loader resolves `; inherits: <lang>` directives and maps standard `@capture.name` scopes (gracefully handling or ignoring Neovim-specific predicates like `#lua-match?` / `#set!`).
- **Automatic Background Updates**: When an embedded `pack.toml` bumps its Tree-sitter `rev` or query URLs in a newer Pluto build, enabled packs auto-rebuild silently in the background on launch—keeping the previous cached `.dylib` and queries active until the new build succeeds, with progress shown in the `NSToolbar` progress indicator.
- Disabling a pack deactivates it (with an option to clean up its cached `.dylib`, queries, and LSP binary).
- No arbitrary executable plugin code runs inside Pluto—only Tree-sitter's C parser and declarative `.scm` queries.

---

### 3.4 LSP & Dual-Layer Highlighting (`PlutoLSP`)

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
1. **Layer 1 (Instant — Tree-sitter)**: Runs incrementally on every keystroke using the latest `RopeSnapshot`. Guarantees zero-flicker syntax highlighting on file open and during rapid edits.
2. **Layer 2 (Semantic — LSP `textDocument/semanticTokens`)**: Requested asynchronously (full + delta updates) from the attached language server. Semantic token spans override Tree-sitter scopes for the same byte ranges, falling back seamlessly to Tree-sitter whenever no server is attached or tokens are stale.

#### LSP Capabilities
- `textDocument/didOpen`, `didChange` (incremental UTF-16 ranges), `didSave`, `didClose`
- `textDocument/semanticTokens/full` & `full/delta`
- `textDocument/publishDiagnostics` (squiggles + gutter icons + scrollbar markers + hover popover + bottom Diagnostics panel + inline end-of-line virtual text)
- `textDocument/inlayHint` (toggleable mid-line virtual text for parameter names and inferred types)
- `textDocument/completion` (auto-triggered on typing + `Ctrl+Space` manual trigger, fuzzy filtering, side documentation preview, and full LSP snippet tab-stop jumping `$1`, `$2`, `${1:default}` via `Tab`/`Shift+Tab`)
- `textDocument/signatureHelp` (floating parameter-hints popup while typing function arguments, highlighting the active parameter)
- `textDocument/hover` (floating Markdown popover with syntax-highlighted code blocks on ~300ms mouse dwell or `Cmd+K Cmd+I`)
- `textDocument/definition` & `references` (`Cmd+Click` / `F12`, showing a floating peek/picker overlay when multiple targets are returned)
- `textDocument/rename` (`F2` inline floating rename input box right over the symbol, applying `WorkspaceEdit` across both open and closed workspace files)
- `textDocument/codeAction` (`Cmd+.`) & `textDocument/formatting` (format on save)
- **Progress & Server Controls**: Pack build progress and LSP `$/progress` indexing appear in a native macOS progress indicator in the `NSToolbar`; restarting/stopping servers and viewing LSP logs are accessed via the Command Palette (keeping the bottom status bar purely informational).

---

### 3.5 Workspace UI & Integrations (`PlutoWorkspace` & `PlutoApp`)

- **Window Chrome, Status Bar, Empty State & Multi-Window**: Hybrid **SwiftUI + AppKit** shell—SwiftUI drives the native macOS 27 Liquid Glass `NavigationSplitView` floating sidebar, `.toolbar` (`Code | Git` mode switch, pane actions, native activity progress indicator), tab bar, breadcrumbs, slim informational bottom status bar (Git branch + diagnostics count on the left; `Ln:Col`, indentation, `LF`/`CRLF`, and language/LSP status on the right), floating overlays, and Git View panes, while an AppKit `NSWindow` / `NSEvent` responder layer handles global chorded keybinds (`Cmd+K ...`), multi-pane focus, `<filename> — <workspace>` window title, document proxy icon (`Cmd+Click` path menu, drag-to-Finder), and dirty dot in the red close button. High-frequency surfaces (Metal code editor, Metal diff inspector, and Ghostty terminal) are custom `NSView`s hosted via `NSViewRepresentable`. When no folder or tab is open, displays a clean minimal empty state (centered muted Pluto emblem, `Cmd+O` / `Cmd+P` / `Cmd+Shift+P` hints, and Recent Projects list). Full native macOS menu bar (`Pluto`, `File`, `Edit`, `Selection`, `View`, `Go`, `Git`, `Terminal`, `Window`, `Help`) with `Cmd+,` opening `~/.config/pluto/config.toml` directly in Pluto.
- **Zoom (`Cmd+=` / `Cmd+-` / `Cmd+0`)**: Ephemeral per-session font zoom scaling both the editor viewport and the embedded Ghostty terminal (does not rewrite `config.toml`; `Cmd+0` resets to `config.toml`).
- **Image & Binary Files**: Images (`.png`, `.jpg`, `.svg`, `.webp`, `.icns`) open in a native `NSImageView` preview tab (checkerboard transparency, dimensions, zoom); other binary files show a clean `"Binary file (size) — Open in Default App"` placeholder with a read-only **hex viewer** toggle.
- **Tabs, Breadcrumbs & Split Panes**: Recursive horizontal/vertical split-pane tree. Single-clicking a file in the sidebar opens a transient preview tab (italic title, replaced by the next single-click); double-clicking or editing promotes it to a permanent tab. Tabs support drag-to-reorder and dragging into new splits. Closing the active tab focuses the most-recently-used (MRU) tab; closing the last tab in a split automatically collapses the empty split pane. Each editor pane displays a subtle top breadcrumb bar showing the file path and enclosing symbol.
- **Symbol & Line Navigation**: Go to Symbol in File (`Cmd+Shift+O`, LSP `documentSymbol` with Tree-sitter fallback), Go to Symbol in Workspace (`Cmd+T`, LSP `workspace/symbol`), and Go to Line:Column (`Ctrl+G`, plus `:line` syntax inside `Cmd+P`).
- **CLI Launcher (`pluto`)**: Bundled `pluto` CLI shim inside `Pluto.app/Contents/MacOS/pluto` (symlinked to `/usr/local/bin/pluto` via `make install`) communicating with the running app over a Unix domain socket. Supports `file:line:col` navigation, directory opening, `-n`/`--new-window`, `-w`/`--wait` (blocks until closed so `EDITOR="pluto -w"` works), `-` (read stdin into an untitled buffer), and `--diff <fileA> <fileB>` (opens two files side-by-side in Pluto's Metal diff viewer).
- **In-Buffer Find & Replace (`Cmd+F` / `Cmd+Opt+F`)**: Floating overlay bar in the top-right of the active editor pane (Zed/VS Code style) with match counter, regex/case/whole-word/in-selection toggles, and live scrollbar match markers.
- **File Explorer Sidebar (`Cmd+B`)**: Backed by debounced `FSEvents` (~100ms) directory watching (skipping circular symlinks, rendering symlinks with a subtle badge); shows dotfiles and `.gitignore`-d entries dimmed (hiding `.git` and `.DS_Store`), with full file management (new file/folder, inline rename, drag-and-drop move, move to Trash via `Cmd+Backspace`, Reveal in Finder, Copy Path / Relative Path).
- **Fuzzy File Finder (`Cmd+P`) & Command Palette (`Cmd+Shift+P`)**: Floating modal overlay (`NSPanel` / overlay view) with nucleo/fzy-style subsequence scoring on a background thread; excludes `.gitignore`-d files by default with a quick toggle.
- **Project Search & Replace (`Cmd+Shift+F`)**: Opens as a dedicated editor tab (Zed-style) backed by a pure Swift parallel file walker excluding `.gitignore`-d files by default (with a quick toggle), literal/regex/case/whole-word & glob filters, multi-line match previews, and batch replace across open buffers and disk files (no external `rg` dependency required).
- **Bottom Drawer (Ghostty Terminal & Diagnostics)**: Collapsible bottom drawer (`Cmd+J` / ``Ctrl+` `` for Terminal, `Cmd+Shift+M` for Diagnostics) that can be full-screened (`Shift+Esc`, Zed-style). The Terminal tab embeds Ghostty (`libghostty` SwiftPM dependency) with Metal rendering, multiple terminal tabs, hardcoded **SF Mono** with appearance/size/zoom sync, and launches the user's login shell (`$SHELL -l`) in the active workspace root with `TERM_PROGRAM=pluto`.
- **Git Integration (Ambient + Dedicated Lazygit-Style Git View)**:
  - Backed asynchronously by the system `git` CLI (respecting `.gitconfig`, SSH keys, and GPG signing with zero C dependencies).
  - **In Editor View (Ambient)**: Branch indicator in status bar, file explorer status badges, live gutter diff hunks + scrollbar markers, and inline hunk preview/stage/revert popover.
  - **Dedicated Git View (`Cmd+Shift+G` or `NSToolbar` mode switch `Code` | `Git`)**: A full-window, separate Lazygit-inspired multi-pane view keeping the code editor uncluttered:
    - *Left stacked panes* (focusable via `1–5` / `Tab`, sub-tabs via `[` / `]`):
      1. **Status**: Current repo, branch, ahead/behind, and active rebase/merge state banner (`Continue` / `Abort`).
      2. **Files** (*Files* / *Submodules*): Staged, unstaged, and untracked files, plus an **always-visible docked Commit box** (subject line with 50/72-char ruler, multiline description, Amend/Sign-off toggles, `Cmd+Enter` to commit, `c` to focus).
      3. **Branches** (*Local* / *Remotes* / *Tags* / *Worktrees*): Checkout, create, merge, rebase, pull/push, and worktree management.
      4. **Commits** (*Commits* / *Reflog*): Commit log with full Lazygit-style interactive rebase (squash, fixup, reword, drop, reorder commits up/down via `GIT_SEQUENCE_EDITOR`, cherry-pick, revert, reset soft/mixed/hard) and **reflog-backed Git Undo / Redo** (`z` / `Cmd+Z`).
      5. **Stash**: Apply, pop, drop, and inspect stashes.
    - *Right main pane (Diff & Conflict Inspector)*:
      - Powered by Pluto's own Metal + Tree-sitter renderer using `git diff --histogram` plus an in-Swift Myers/LCS token diff for word-level intra-line highlights; shows **Side-by-Side split diff by default** with a one-key toggle to **Unified diff**.
      - Supports hunk-level and line-level staging, unstaging, and discarding (`Space` / `d`).
      - **Inline Conflict Resolver**: For conflicted files, highlights conflict blocks with one-click / single-key **Accept Current**, **Accept Incoming**, **Accept Both**, or **Edit Manually in Code View**.
    - *Controls*: Lazygit-style single-key actions when not typing in the commit box (`Space` stage/unstage, `a` stage all, `c` focus commit box, `d` discard, `p` pull, `P` push, `s` squash, `r` reword, `z`/`Cmd+Z` undo, `1–5` panes, `[`/`]` sub-tabs, arrow keys to navigate), all customizable in `keymap.toml` under `[GitView]`, alongside native macOS mouse & context-menu support.

---

### 3.6 Configuration & Appearance (`PlutoConfig`)

- **Paths & Hierarchy**:
  - `~/.config/pluto/config.toml` — global editor settings (font size, line height, tab width, rulers, enabled packs list, format-on-save, LSP overrides; font family is hardcoded to **SF Mono** for both editor and terminal)
  - `~/.config/pluto/keymap.toml` — Zed-style context-aware keybindings (`Global`, `Editor`, `Sidebar`, `Terminal`, `Palette`, `GitView`)
  - **`.pluto/config.toml`** — optional per-workspace config overrides layered on top of global `config.toml`
- **Bootstrapping**: `~/.config/pluto/` is left untouched on first launch until the user opens Settings (`Cmd+,`), edits keymaps, or enables a pack—at which point Pluto writes cleanly commented default `config.toml` / `keymap.toml` files.
- **TOML Parser**: Hand-written, zero-dependency TOML parser inside `PlutoConfig` (covering tables, inline tables, arrays, strings, numbers, booleans, comments).
- **Defaults**: Hardcoded **SF Mono** (for both editor and terminal) at **13pt** default, line height **1.45**, `ligatures = false`, `soft_wrap = false`, `auto_save = "on_focus_loss"`, `trim_trailing_whitespace = true`, `ensure_final_newline = true`.
- **Syntax Highlighting Palette & Appearance**:
  - Uses built-in **Xcode Default Light** and **Xcode Default Dark** syntax highlighting palettes (no custom theme config or theme files).
  - Syntax colors map directly to hierarchical Tree-sitter/`nvim-treesitter` capture keys (e.g., `@function.call` falls back to `@function`, `@keyword.return` falls back to `@keyword`). LSP semantic token types/modifiers map onto the exact same capture hierarchy so highlighting stays unified.
- **Live Reload**: `DispatchSource.makeFileSystemObjectSource` watches `config.toml` and `keymap.toml` and pushes updated immutable snapshots to all open windows immediately.
- **Appearance Switching**: Observes `NSApp.effectiveAppearance` to automatically switch between Xcode Default Light and Xcode Default Dark following macOS system appearance.

---

## 4. v1.0 Full Build & Verification Scope

Pluto v1.0 is built as a complete, cohesive system in a single end-to-end delivery:

### Core & Infrastructure
- [ ] SwiftPM workspace (`Package.swift` targeting macOS 27.0+ with `tree-sitter` and `libghostty` SwiftPM dependencies)
- [ ] `Makefile` (`make build`, `make test`, `make app`, `make install`) compiling `.metal` → `.metallib`, generating programmatic `AppIcon.icns` (minimalist macOS squircle, deep cosmic indigo/slate gradient, stylized Pluto planet + tilted orbit ring), assembling ad-hoc signed `build/Pluto.app` with UTI "Open With Pluto" associations, and installing to `/Applications/Pluto.app` + `/usr/local/bin/pluto`
- [ ] `PlutoCore`: B-tree Rope (UTF-8 + line/UTF-16 metrics, CoW snapshots), `SelectionSet`, multi-cursor editing, undo/redo, auto-closing pairs, indentation detection, LF/CRLF preservation, lossy non-UTF-8 preview, large-file guardrails
- [ ] `PlutoConfig`: Zero-dependency TOML parser, `config.toml` (13pt / 1.45 defaults, SF Mono hardcoded), `keymap.toml` (including `[GitView]`), built-in Xcode Default Light & Dark hierarchical `@capture` syntax palettes, live reload, automatic macOS light/dark appearance switching

### Rendering & Editor UX
- [ ] `PlutoRenderer`: CoreText line shaping, Metal glyph atlas (monochrome + emoji), 120Hz smooth pixel scrolling with momentum, soft wrap (`Opt+Z` + per-language override), code folding (`folds.scm`), unified virtual text (inlay hints + end-of-line diagnostics), matching brackets, indent guides, selection whitespace markers, scrollbar markers (no minimap), `NSTextInputClient` (IME)
- [ ] `PlutoApp`: Multi-window SwiftUI + AppKit shell (`NavigationSplitView` Liquid Glass sidebar, `.toolbar`, slim bottom status bar, top editor breadcrumb bar, AppKit `NSWindow`/`NSEvent` keybind router, `NSViewRepresentable` Metal/Ghostty bridges), tabs (preview/permanent, drag-to-reorder/split), recursive splits, floating `Cmd+F` Find & Replace, Hot Exit + auto-save on focus loss, external disk change auto-reload / conflict banner, bundled `pluto` CLI shim over Unix socket IPC

### Embedded Packs, Tree-sitter & Multi-LSP
- [ ] `PlutoPacks`: Embedded catalog of all v1.0 language packs in `Resources/Packs/` (Swift, Rust, TypeScript/JS/TSX, Python, Go, C/C++, JSON, YAML, TOML, Markdown, HTML, CSS, Bash, Zig, Lua) — dormant by default with non-blocking enable banner
- [ ] On-enable pack build pipeline: `clang` local Tree-sitter grammar compile → `.dylib` + `dlopen`, pinned `nvim-treesitter` query fetch with local fallback + `; inherits:` resolution
- [ ] `PlutoLSP`: Multi-LSP per language (`[[lsp]]`), monorepo `(server, nearest root_marker)` scoping, `$PATH`-first > `github-release` > managed runtimes (`cargo`/`go`/`uv`/`pip`/`npm`), JSON-RPC transport, dual-layer semantic tokens + Tree-sitter fallback, diagnostics (squiggles + gutter + scrollbar + hover + Diagnostics drawer + inline virtual text), completions + snippet tab-stops, hover, go-to-definition/references/rename, code actions, inlay hints, LSP + external CLI formatting

### Workspace, Git View & Ghostty Terminal
- [ ] `PlutoWorkspace`: File explorer sidebar (`Cmd+B`) with full CRUD & `FSEvents`, fuzzy file finder (`Cmd+P`), command palette (`Cmd+Shift+P`), symbol & line nav (`Cmd+Shift+O`, `Cmd+T`, `Ctrl+G`), pure Swift parallel Project Search & Replace tab (`Cmd+Shift+F`)
- [ ] Bottom drawer (`Cmd+J` / ``Ctrl+` `` Terminal, `Cmd+Shift+M` Diagnostics, `Shift+Esc` full-screen) embedding Ghostty (`libghostty`) with multiple terminal tabs & appearance sync
- [ ] Ambient Git cues in Editor View + dedicated Lazygit-style **Git View** (`Cmd+Shift+G` / toolbar `Code | Git` toggle): stacked Status / Files (Files, Submodules + docked Commit box) / Branches (Local, Remotes, Tags, Worktrees) / Commits (Commits, Reflog + interactive rebase + reflog undo/redo) / Stash panes + Metal/Tree-sitter side-by-side/unified diff inspector with hunk/line staging and inline conflict resolver

### Verification (`make test` & `make app`)
- [ ] Comprehensive `swift test` suites covering Rope invariants/fuzzing, multi-cursor & undo/redo, TOML parser & capture scope fallback, pack manifest/query `; inherits:` resolution, LSP JSON-RPC/UTF-16/semantic-token decoding, parallel search & fuzzy scoring, Git CLI porcelain/diff/rebase parsing, and Hot Exit persistence
- [ ] Clean release build (`make app`) verifying `.metallib` compilation, `Pluto.app` bundle structure, and launch smoke test
