# Pluto

A small, opinionated code editor for macOS, built for one person's daily use. The interface is Swift and AppKit, the core is Rust.

- Rust, Go, TypeScript, TSX, JavaScript, Python, C, Swift, HTML, CSS, Markdown, JSON, TOML, YAML, LaTeX and Typst
- Completion, errors, renaming and formatting through language servers, which Pluto can install and keep up to date
- Project search by text, regular expression, symbol or code pattern, with results you can edit in place
- Live Markdown, with previews for Markdown and Typst
- A terminal, tabs and splits, multiple cursors, and Zed's shortcuts

[docs/design.md](docs/design.md) describes everything Pluto does and why. [CONTEXT.md](CONTEXT.md) explains the words the code uses, and [docs/adr](docs/adr) records the larger decisions.

## Building

You need an Apple silicon Mac with macOS 27, Xcode 27, and Rust. Two of the grammars, LaTeX and Swift, also need the `tree-sitter` program:

```sh
npm install --global tree-sitter-cli@0.27.3
```

Then:

```sh
scripts/fetch-grammars.sh   # downloads the grammars; only needed again when Grammars/pins.txt changes
scripts/build-app.sh        # makes build/Pluto.app
```

The first build also downloads Ghostty's terminal library and the Rust packages. Move `build/Pluto.app` to Applications if you like. There is no installer, and Pluto does not update itself.

For a `pluto` command in the terminal, choose Pluto > Install “pluto” Command. It opens folders and files: `pluto .`, `pluto src/main.rs:22`.

## Using it

- Open a folder to work on a project. Pluto asks whether to trust it before it runs language servers there.
- Files save by themselves when you leave them, and are formatted on the way. ⌥⌘S saves without formatting, and ⇧⌘I formats without saving.
- ⌘P finds files and ⇧⌘F searches the project. The Help menu searches every command.
- Settings are in Pluto > Settings, stored in `~/.config/pluto/settings.json`.
- A project's snippets go in `.pluto/snippets.json`.

## Working on Pluto

| Folder | What is in it |
| --- | --- |
| `App` | The app: windows, editor, previews, language servers |
| `Main` | The program that starts it |
| `Formulas` | A helper that draws math |
| `core` | The Rust core: search, Git, installing servers, compiling grammars |
| `Packages/CodeEditTextView` | The text view, changed from the original for long lines and speed |
| `Resources` | The app icon, file icons, and what the previews need |
| `Grammars`, `Resources/queries` | Tree-sitter grammars and the queries that colour them |
| `Tests` | The app's tests, which run without showing windows |

`scripts/test.sh` runs every test, and `scripts/format.sh` formats the code. On GitHub:

- Every push and pull request is tested.
- Every push is formatted. If that changes anything, GitHub commits it, so pull before you go on.
- Every Monday `scripts/update-grammars.py` updates the grammars and their queries. The update is only committed when all tests pass.

`scripts/add-language.py zig` adds a language. [docs/adding-a-language.md](docs/adding-a-language.md) explains what it does and what to check afterwards.

## Licences

Pluto itself has no licence. The components it includes keep theirs, next to their files in `Resources` and `Packages`.
