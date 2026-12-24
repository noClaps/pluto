#!/bin/sh
# Formats Pluto's own code: Swift, Rust, JavaScript, TypeScript, CSS, YAML and Python.
# Copies of other projects keep their own style, and Neovim's queries have to stay exactly as they are.
# Needs bun and uv, which get the versions named here.
set -eu
cd "$(dirname "$0")/.."
git ls-files -z -- '*.swift' ':!Packages' | xargs -0 xcrun swift-format format --in-place --parallel --configuration .swift-format
cargo fmt --manifest-path core/Cargo.toml
git ls-files -z -- '*.js' '*.ts' '*.css' '*.yml' ':!Packages' ':!Resources/emmet.js' ':!Resources/katex' ':!Resources/mermaid' ':!Resources/terminal' | xargs -0 ${OXFMT:-bunx oxfmt@0.84.0}
git ls-files -z -- '*.py' | xargs -0 ${RUFF:-uvx ruff@0.17.8} format --quiet
