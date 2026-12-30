# Pluto

A small, opinionated code editor for macOS, built for one person's daily use. The interface is Swift and AppKit, the core is Rust.

- Rust, Go, TypeScript, TSX, JavaScript, Python, C, Swift, HTML, XML with SVG, CSS, SCSS, SQL, Bash, Makefiles, Markdown, JSON, JSONC, TOML, YAML, LaTeX, Typst, diffs and Git’s own files
- Completion, errors, renaming and formatting through language servers, which Pluto can install and keep up to date
- Project search by text, regular expression, symbol or code pattern, with results you can edit in place
- Live Markdown, and previews for Typst and SVG
- A small web server for any folder of the project, for this Mac only
- A terminal, tabs and splits, multiple cursors, and Zed's shortcuts

[docs/design.md](docs/design.md) describes everything Pluto does and why. [CONTEXT.md](CONTEXT.md) explains the words the code uses, and [docs/adr](docs/adr) records the larger decisions.

## Building

You need an Apple silicon Mac with macOS 27, Rust, and Apple’s Command Line Tools 27 (`xcode-select --install`). Xcode 27 works too, and is only needed for changing the icon. Then:

```sh
scripts/install.sh     # builds Pluto and puts it in Applications
scripts/build-app.sh   # only makes build/Pluto.app
scripts/build-icon.sh  # compiles the icon again after a change, with Xcode
```

The first build also downloads Ghostty's terminal library, the Rust packages and the file icons. Pluto does not update itself: run `scripts/install.sh` again for a newer version.

For a `pluto` command in the terminal, choose Pluto > Install “pluto” Command. It opens folders and files: `pluto .`, `pluto src/main.rs:22`.

## Using it

- Pluto comes without grammars. The first time you open a file of some language, it asks to download and compile its highlighting.
- Open a folder to work on a project. Pluto asks whether to trust it before it runs language servers there.
- Files save by themselves when you leave them, and are formatted on the way. ⌥⌘S saves without formatting, and ⇧⌘I formats without saving.
- ⌘P finds files and ⇧⌘F searches the project. The Help menu searches every command.
- Settings are in Pluto > Settings.
- Snippets for math are built in. Settings > Snippets changes them and adds your own, and a project's go in `.pluto/snippets.json`.

## Working on Pluto

| Folder | What is in it |
| --- | --- |
| `Sources/PlutoApp` | The app: windows, editor, live Markdown, previews, installing language servers and grammars |
| `Sources/Pluto` | The program that starts it |
| `Sources/LanguageList`, `Sources/LanguageTool`, `Plugins` | What reads `languages.json`, for the app and while building |
| `Sources/CrashLog`, `Sources/CrashTest` | What writes a log when Pluto crashes, and a program that crashes for its tests |
| `Sources/TreeSitter` | The header of the parser, whose code comes with the Rust core |
| `crates/pluto-core` | The Rust core: finding files, searching them, comparing texts |
| `Packages/CodeEditTextView` | The text view, changed from the original for long lines and speed |
| `Tests` | The app's tests, which run without showing windows |
| `Resources` | The app icon, the terminal's files, and the names of math commands |
| `languages.json` | Every language: its files, grammar, queries, icon and servers |

`scripts/test.sh` runs every test. It downloads every language once, and LaTeX and Swift need the `tree-sitter` program for that: `npm install --global tree-sitter-cli@0.27.3`. On GitHub:

- Every push and pull request is tested.
- Every Monday `LanguageTool update` looks for newer commits of what `languages.json` names. Only what passes the tests is committed.

To bring snippets from Obsidian’s Latex Suite: `swift run LanguageTool latex-suite <the plugin’s data.json> .pluto/snippets.json`.

When Pluto crashes, it leaves a log in `~/Library/Logs/Pluto`. `scripts/crash.sh` shows the newest one with the lines of the source it went through, as long as `build/symbols` still has that build (the last ten).

To add a language, add an entry to `languages.json`. [docs/adding-a-language.md](docs/adding-a-language.md) explains the fields.

## Licences

Pluto is under the [BSD Zero Clause License](LICENSE): do with it what you like. The components it includes keep their own licences, next to their files in `Resources` and `Packages`. That goes for the text view too, which is MIT with the changes made here.
