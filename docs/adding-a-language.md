# Adding a language

```sh
scripts/add-language.py zig
```

The name is the one in [nvim-treesitter's list](https://github.com/nvim-treesitter/nvim-treesitter/blob/main/lua/nvim-treesitter/parsers.lua), such as `c_sharp` for C#. The script finds everything and checks it before it changes any file, then builds Pluto and checks the grammar the way an update does. `--dry-run` only shows what it found.

| Part | Where it comes from | To choose it yourself |
| --- | --- | --- |
| Grammar and queries | nvim-treesitter | |
| Name, extensions, file names | GitHub's list of languages and the grammar | `--name`, `--extensions` |
| Comments and indentation | Neovim's settings for the language | `--line-comment`, `--block-comment`, `--indent`, `--tabs` |
| Example that updates are checked against | The grammar's tests, or GitHub's samples | `--sample` |
| Icon | [Devicon](https://devicon.dev) | `--icon` |
| Language server | [Mason's list](https://mason-registry.dev/registry/list) and Neovim's settings for it | `--server` |

When there are several language servers it asks which one you want. To add another server later, run it again with `--server`. A server that Pluto cannot install by itself is used when it is on your PATH.

## Afterwards

1. Read what the script lists under "To look at", and `git diff`.
2. Run `scripts/test.sh`, then `scripts/build-app.sh`, and open a file. Look at the colours and the icon in light and dark, and try folding, breadcrumbs, ⌘/ and Return inside a block.
3. Install the server from Pluto and see that completion and errors work. The script checks that the download exists, not that the server runs. To keep a test for it, add one beside `testOwnGo` in `Tests/AppTests.swift`; the comment above those tests says how to run them.
4. If two servers format the language, name it in `formats` of the one that should. Correct the server table in `docs/design.md`, where the script writes the server under both completion and formatting.

If something is wrong, `git checkout . && git clean -fd Resources` takes it all back when nothing else was changed.

## Where the defaults may not be enough

Most languages need nothing here. Try each one, and change it if it is wrong:

- **Symbols and breadcrumbs:** `kinds` and `symbols(in:)` in `App/Syntax.swift` recognise declarations by the names the grammar gives them.
- **Symbol search:** `defines` in `core/src/code.rs` does the same for project search.
- **Pattern search:** `expando_char` in `core/src/code.rs` needs a letter for languages where `$` cannot be part of a name. `pattern` can wrap a pattern in a function if the language does not allow statements at the top of a file.
- **Indentation:** Return after a bracket indents. A language that starts blocks another way, like Python's colon, needs adding to the check in `App/CodeTextView.swift`.

## What the script changes

| File | What it adds |
| --- | --- |
| `Grammars/pins.txt` | The grammar's id, address, revision, folder, and `ready`, or `generate` when it comes without `src/parser.c`. The first four are exactly as in Neovim's list, because Pluto compares them to see whether there is an update. |
| `Package.swift`, `Grammars/include/grammars.h` | The grammar as a part of the build, and its function |
| `Resources/queries` | Neovim's queries, and those they inherit from. Do not edit them: a changed file would be offered as an update straight away. |
| `Language.all` in `App/Language.swift` | The entry. The other properties are explained there. |
| `samples` in `App/Grammars.swift` | The example |
| `Resources/icons`, `FileIcon` in `App/Style.swift` | The icon, its extensions, and a tint if it would vanish on a dark background |
| `ServerKind.all` in `App/Servers.swift` | The server. The properties are explained there. |
| `README.md`, `docs/design.md` | The lists of languages |
