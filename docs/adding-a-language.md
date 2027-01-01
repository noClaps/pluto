# Adding a language

Add an entry to [languages.json](../languages.json), under `languages`, and build. That is all. If something is missing or wrong, the build stops and names the entry and the field. Nothing is guessed.

The key, such as `toml`, is the language's id: a-z, 0-9 and `_`. Code blocks in Markdown use it too.

| Field | What it says |
| --- | --- |
| `name` | What the menus call it |
| `extensions` | In lowercase, without the dot |
| `filenames` | Optional. Whole file names, such as `Cargo.lock`. They can start with folders, as in `.git/config`, and each part can have one `*`, as in `tsconfig.*.json`. |
| `interpreters` | Optional. Programs whose name after `#!` on the first line says that a file is in this language, without a version. Only counts where the file's name says nothing. |
| `aliases` | Optional. Other names for it in Markdown's code blocks |
| `comment` | Optional. `line`, such as `"#"`, and `block`, such as `["/*", "*/"]`, or one of them |
| `pairs` | What closes itself when typed, such as `"()"` |
| `prose` | Optional. `true` for text that wraps |
| `closesTags` | Optional. `true` if typing `<a>` adds `</a>` |
| `tabs` | Optional. `true` if it only works when indented with tabs |
| `spaces` | Optional. `true` if spaces at the ends of lines mean something, so saving has to keep them |
| `icon` | See below |
| `grammar`, `queries` | See below |
| `parts` | Optional. More grammars that only work together with this one, each with its own `grammar`, `queries` and `example`. Only Markdown needs it. |
| `example` | Lines of code without mistakes. A new version of the grammar has to parse them before Pluto uses it. |
| `servers` | Optional. The language servers, in the order they are asked. See below |

## Grammar

| Field | What it says |
| --- | --- |
| `url` | The repository, on GitHub, GitLab or Codeberg |
| `revision` | A whole commit |
| `branch` | Optional. Where newer commits are looked for, if not on the main branch |
| `folder` | Optional. Where the grammar is, if not at the top |

Pluto finds the rest itself. It compiles `src/parser.c`, and `src/scanner.c`, `.cc` or `.cpp` if there is one. Without `src/parser.c` it has the `tree-sitter` program make it.

## Queries

`highlights` is needed. `injections`, `folds`, `locals` and `symbols` are optional. `symbols` marks characters that are drawn dimmer.

Each is an address, a line of a query written right there, or a list of both that is joined in order. When a query starts with `; inherits:`, list the ones it names before it. Put the commit in the address, as in `https://raw.githubusercontent.com/<owner>/<repository>/<commit>/<path>`, so that it cannot change by itself.

Pluto understands the rules in Neovim's queries, but not every rule there is. It says so when it meets another one.

## Icon

The address of an SVG, or an object with it as `url`. There, `light` and `dark` are optional and draw it in one colour in that appearance: `"#1D63ED"`, or `"text"` for the colour of text. Where there is no logo, `symbol` names one of Apple's SF Symbols instead.

Files without a language of their own, or that look different from the rest of their language, are under `icons` at the end of the file, with `extensions` and `filenames`.

## Servers

| Field | What it says |
| --- | --- |
| `name` | The server's name, which is also its key in the settings |
| `languageId` | Optional. What the server calls the language, if not by its id |
| `command` | The program to look for on PATH, and its arguments. The copy that Pluto installs gets the same ones. |
| `minimumVersion` | Optional. The oldest major version on PATH that works, such as `7`. Pluto asks the program with `--version`, and uses its own copy instead of an older one. |
| `install` | Optional. Where Pluto gets it: see below. Without it, Pluto only uses one that is on PATH. |
| `helpers` | Optional. Programs the server looks for on PATH and does more with, each with `from`, on GitHub, and `program`. Pluto offers them together with the server. |
| `needs` | Optional. A `program` it cannot work without, and the `advice` to show when that is missing |
| `formats` | Optional. `true` if this one formats the language, and not another |
| `ownHome` | Optional. `true` if it writes to the home folder even though Pluto names other folders for caches and logs. It then gets a home folder of its own, with links to `.gitconfig`, `.netrc` and `.npmrc`. |
| `settings`, `options` | Optional. What it is sent |
| `section` | Optional. Where in `settings` the user's own options go |

`install` has `from` and `program`:

| `from` | `program` is |
| --- | --- |
| `github:<user>/<repository>/<file>`, where the file is a download of the latest release, with `*` for a version | the program inside the download |
| `npm:<package>` | its path inside the package |
| `go:<package>` | the program Go builds |

A server that several languages use is written out in each of them. It has to be the same everywhere, since one copy serves them all.

## Afterwards

Run `scripts/test.sh`, which downloads and checks the language. Then run `scripts/build-app.sh` and open a file.

Every Monday GitHub looks for newer commits of everything the file names, and keeps those that pass the tests.

## What stays in the code

Behaviour that is new to Pluto. Today that is:

- **Live Markdown, Typst's preview and export, Emmet, and math.**
- **Symbols and breadcrumbs:** `kinds` and `symbols(in:)` in `Sources/PlutoApp/Languages/Syntax.swift` recognise declarations by the names the grammar gives them. Common names already work.
- **Symbol search:** `defines` in `crates/pluto-core/src/code.rs` does the same for project search.
- **Pattern search:** `expando_char` in `crates/pluto-core/src/code.rs` needs a letter for languages where `$` cannot be part of a name. `pattern` can wrap a pattern in a function if the language does not allow statements at the top of a file.
- **Indentation:** a file keeps what it has, then follows its `.editorconfig`, then uses 4 spaces until a formatter writes something else. Return after a bracket indents. A language that starts blocks another way, like Python's colon, or Bash's `then`, needs adding to the check in `Sources/PlutoApp/Editor/CodeTextView.swift`.
