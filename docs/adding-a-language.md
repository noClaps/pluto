# Adding a language

A language needs a tree-sitter grammar, Neovim's queries for it, and an entry in Pluto's list. A language server is optional. Adding one means rebuilding Pluto.

The examples add Zig, whose id is `zig`. Use the id that [nvim-treesitter's list](https://github.com/nvim-treesitter/nvim-treesitter/blob/main/lua/nvim-treesitter/parsers.lua) uses. It has to match the grammar's `tree_sitter_zig` function and the name of the query folder.

## 1. The grammar

1. Find the language in that list, and add a line to `Grammars/pins.txt`:

   ```
   zig https://github.com/tree-sitter-grammars/tree-sitter-zig <revision> . ready
   ```

   The parts are the id, the address, the revision, the folder of the grammar in its repository, and how it comes. Copy the address, `revision` and `location` exactly, with `.` when there is no `location`. Pluto compares this line with Neovim's list to see whether there is an update. The last part is `ready` when the repository contains `src/parser.c`, and `generate` when the list says `generate = true`.

2. Download it:

   ```sh
   scripts/fetch-grammars.sh
   ```

3. Add it to `grammars` at the top of `Package.swift`. The path is inside `Grammars/repos`, and the last value says whether the grammar has a `src/scanner.c`:

   ```swift
   ("zig", "tree-sitter-zig", false),
   ```

4. Declare it in `Grammars/include/grammars.h`:

   ```c
   const TSLanguage *tree_sitter_zig(void);
   ```

## 2. The queries

Copy `highlights.scm`, `injections.scm`, `folds.scm` and `locals.scm`, those that exist, from nvim-treesitter's `runtime/queries/zig` to `Resources/queries/zig`. Take them from the same commit as the revision above, because queries only fit the grammar they were written for.

If a query starts with `; inherits: other`, `Resources/queries/other` has to be there too.

Do not edit these files. Pluto compares them with Neovim's to see whether there is an update, so a changed one would be offered as an update straight away.

## 3. The entry

Add the language to `Language.all` in `App/Language.swift`:

```swift
.init(id: "zig", name: "Zig", extensions: ["zig", "zon"], builtIn: tree_sitter_zig(), lineComment: "//", pairs: "(){}[]\"\"''"),
```

The other properties are explained there: file names without an extension, block comments, tabs or spaces, prose, and closing tags.

Then add a short example to `samples` in `App/Grammars.swift`. It should be correct code that uses each common part of the language once: a comment, a function, a type, a string, a loop. Before Pluto uses an updated grammar, it checks that the grammar still reads this example.

## 4. The icon

Add `Resources/icons/zig.svg`, from [Devicon](https://devicon.dev) if it is there, and map the extensions to it in `FileIcon` in `App/Style.swift`. An icon that is hard to see on a light or dark background can get a colour in `tints`. Without an icon the file gets a system symbol.

## 5. The language server

Add it to `ServerKind.all` in `App/Servers.swift`:

```swift
.init(id: "zls", languages: ["zig": "zig"], commands: [["zls"]], source: github("zigtools/zls", "zls-aarch64-macos.tar.xz", "zls"), own: ["zls"]),
```

- `languages` maps Pluto's id to the name the language server protocol uses.
- `commands` are the ways to start it when it is on PATH.
- `source` is where Pluto gets it when it is not: `github(repository, file, program)` or `npm(package)`. Leave it out for a server that comes with a toolchain, and explain in `needs` what to install. Check the file's name in the project's latest release; `*` stands for a version number.
- `own` is the command inside Pluto's own copy.
- `formats` lists languages this server should format when several could.

If an existing server handles the language, add the language to that server's `languages` instead.

## 6. Where the defaults may not be enough

Most languages need nothing here. Try each one, and change it if it is wrong:

- **Symbols and breadcrumbs:** `kinds` and `symbols(in:)` in `App/Syntax.swift` recognise declarations by the names the grammar gives them.
- **Symbol search:** `defines` in `core/src/code.rs` does the same for project search.
- **Pattern search:** `expando_char` in `core/src/code.rs` needs a letter for languages where `$` cannot be part of a name. `pattern` can wrap a pattern in a function if the language does not allow statements at the top of a file.
- **Indentation:** Return after a bracket indents. A language that starts blocks another way, like Python's colon, needs adding to the check in `App/CodeTextView.swift`.

## 7. Checking it

1. Build and run every test:

   ```sh
   scripts/test.sh
   ```

2. Compile the grammars the way an update does, and check each one against its example:

   ```sh
   PLUTO_GRAMMARS=local PLUTO_DOWNLOADS=$(mktemp -d) swift test --filter 'AppTests/testDownloadingGrammars$'
   ```

3. If you added a server, add a test for it beside `testOwnGo` in `Tests/AppTests.swift`. The comment above those tests says how to run them.

4. Build the app with `scripts/build-app.sh` and open a file. Look at the colours in light and dark, and try folding, breadcrumbs, ⌘/ and Return inside a block.

Finally, add the language to the lists in `README.md` and `docs/design.md`.
