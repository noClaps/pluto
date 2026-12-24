# Highlight with tree-sitter, refined by semantic tokens

Each language uses a tree-sitter grammar with Neovim's queries, pinned together, with the language server's semantic tokens layered on top when they arrive. The same tree drives folding, indentation, bracket matching, symbols and breadcrumbs.

We considered using each language's first-party parser, as Xcode does for Swift. That needs a separate integration per language, many such parsers cope badly with half-typed code, and a parser alone cannot tell a type from a constant. Semantic tokens supply that part, often from the first-party tools.

## Consequences

Neovim's queries use rules other tools lack, such as `#lua-match?`, so Pluto needs a small adapter.

Pinning them together also makes it possible to update both without a rebuild: see [0004](0004-compile-newer-grammars-on-the-mac.md).
