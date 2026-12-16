<p align="center">
  <img src="website/assets/pluto-icon.png" alt="Pluto Icon" width="96" height="96" />
</p>

<h1 align="center">Pluto</h1>

<p align="center">
  A fast, minimal, macOS-native code editor built with Rust and GPUI.
</p>

---

## Overview

Pluto is a native macOS 27.0+ code editor focused on 120Hz GPU-accelerated performance, clean macOS craft, and zero unnecessary bloat.

- **Rust + GPUI Stack:** Built with Rust and [`gpui-kit`](https://gpui-kit.com) on GPUI's native macOS Metal backend and CoreText text shaping, with subtle macOS window vibrancy and built-in **Xcode Default Light & Dark** syntax palettes.
- **Document Core:** UTF-8 B-tree Rope (`ropey`) with byte, UTF-16, and line metrics, O(1) copy-on-write snapshots, multi-cursor editing, auto-save on focus loss, and Hot Exit.
- **Embedded Dormant Language Packs:** 18 declarative TOML language packs ship inside `Pluto.app` and stay dormant until enabled—compiling Tree-sitter grammars via `clang`, fetching pinned `nvim-treesitter` queries, and resolving multi-LSP servers `$PATH`-first.
- **Dedicated Git View:** A full-window, Lazygit-style Git mode (`⇧⌘G`) backed by the system `git` CLI and Pluto's GPUI side-by-side diff engine.
- **Integrated Terminal:** Collapsible Ghostty (`libghostty-vt`) terminal drawer (`⌘J` / `⌃\``) rendered directly in GPUI with multiple tabs and `⇧⎋` full-screen toggle.
- **TOML Configuration:** Live-reloaded `~/.config/pluto/config.toml`, `keymap.toml`, and optional `.pluto/config.toml` workspace overrides.

## Requirements

- macOS 27.0 or later (Apple Silicon)
- Rust toolchain (`cargo` / `rustc`) and Xcode Command Line Tools (`clang`)

## Documentation

- [ARCHITECTURE.md](ARCHITECTURE.md) — Full v1.0 architecture, subsystem design, and build specification.
- [website/](website/) — Marketing website (deployed via GitHub Pages).
