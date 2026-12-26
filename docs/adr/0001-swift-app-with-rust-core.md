# Swift owns the window and the text; Rust does the rest

Pluto must feel like a native Mac app and only ever run on macOS, so the UI is Swift and AppKit. Swift also owns the text, cursors, undo and syntax tree, because everything that must update before the next frame has to live together. Rust handles work that may lag slightly behind: file finding, project search, and comparing texts. It never holds the authoritative text.

Rust also ran the language servers at first. That needed none of its libraries, while Swift already had everything else about servers, so it moved to Swift: one place for it, and no messages copied across the border.

## Considered options

- **All Rust with GPUI**: one language and very fast, but it draws its own controls and would feel like Zed, not a Mac app.
- **Rust owns the text**: would mean writing our own text view, or keeping two copies in sync on every keystroke. Worth revisiting only if ADR-0003 fails, and tree-sitter would move with it.
