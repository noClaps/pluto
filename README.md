<p align="center">
  <img src="website/assets/pluto-icon.png" alt="Pluto Icon" width="96" height="96" />
</p>

<h1 align="center">Pluto</h1>

<p align="center">
  A fast, minimal, macOS-native code editor built with Swift, SwiftUI, AppKit, Metal, and CoreText.
</p>

---

## Overview

Pluto is a native macOS 27.0+ code editor focused on crisp performance, clean macOS craft, and zero unnecessary bloat.

- **Native macOS Stack:** Swift 6, SwiftUI macOS 27 Liquid Glass chrome (`NavigationSplitView`, toolbar, overlays, Git View), AppKit keybind/window routing, CoreText text shaping, and a custom 120Hz Metal glyph-atlas renderer.
- **Document Core:** UTF-8 B-tree Rope with byte, UTF-16, and line metrics, copy-on-write snapshots, multi-cursor editing, auto-save on focus loss, and Hot Exit.
- **Embedded Dormant Language Packs:** 18 declarative TOML language packs ship inside `Pluto.app` and stay dormant until enabled—compiling Tree-sitter grammars via `clang`, fetching pinned `nvim-treesitter` queries, and resolving multi-LSP servers `$PATH`-first.
- **Dedicated Git View:** A full-window, Lazygit-style Git mode (`⇧⌘G`) backed by the system `git` CLI and Pluto's Metal side-by-side diff engine.
- **Integrated Terminal:** Collapsible Ghostty (`libghostty`) terminal drawer (`⌘J` / `⌃\``) with multiple tabs and `⇧⎋` full-screen toggle.
- **TOML Configuration:** Zero-dependency live-reloaded `~/.config/pluto/config.toml`, `keymap.toml`, and optional `.pluto/config.toml` workspace overrides.

## Requirements

- macOS 27.0 or later (Apple Silicon)
- Xcode Command Line Tools (or full Xcode for precompiled `.metallib` shaders)

## Documentation

- [ARCHITECTURE.md](ARCHITECTURE.md) — Full v1.0 architecture, subsystem design, and build specification.
- [website/](website/) — Marketing website (deployed via GitHub Pages).
