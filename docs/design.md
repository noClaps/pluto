# Pluto design

What was agreed while planning. Terms are defined in [CONTEXT.md](../CONTEXT.md), and the reasons behind the big choices are in [adr/](adr/). Exact sizes live in [Style.swift](../Sources/PlutoApp/Support/Style.swift).

## Scope

- The icon is [Pluto.icon](../Resources/Pluto.icon), in layers, navy in both light and dark. Compiled in `Resources/icon`, so that building needs only Apple’s Command Line Tools. After a change, `scripts/build-icon.sh` compiles it again, which needs Xcode.
- A personal editor for one user. macOS 27 only, built from source and put in Applications by `scripts/install.sh`, no self-update, except for language servers and grammars. Public on GitHub under the BSD Zero Clause License, keeping the notices of components it uses.
- Not included: AI, debugger, collaboration, plugins, command palette, minimap, git view, project-wide symbol search.
- Finished when a full day of work on ncc, discuit or Pluto itself needs no other editor.
- Fast enough when a window appears within half a second, a key takes under 16 ms and the first one after a pause under 33 ms, and a 10 MB file opens within 100 ms and stays smooth. So does a file that is one very long line, wrapped or not: only the part in view is laid out again and coloured. Slow parsing and colouring happen in the background, and the old colours stay until the new ones arrive.
- Nothing may hold up the app, however strange a file is. What could take long is given up or moved to the background after 50 ms: colouring, embedded code, searching in a file and matching patterns. Named pipes and devices are never read, since that could wait forever.

## Window

- One project per window. No title bar: the top row holds the window buttons, sidebar button, history arrows, tabs and a new-tab button, in a row as tall as a standard toolbar. The sidebar button is toolbar-sized (36 pt); tabs are 24 pt, and the arrows and new-tab button are small.
- Sidebar on the left, full height, files only, ⌘B. The project switcher sits beside the window buttons. It brings an open project's window forward, otherwise opens a new window.
- One sidebar button slides with the sidebar's edge and rests beside the window buttons.
- Any number of panes in both directions, made by dragging a tab to an edge. A pane closes with its last tab unless it is the only one. Panes at the top of the window use the tall row; lower panes use the 36 pt row.
- Status bar beside the sidebar. Left: branch, problem counts, served folders, server progress. Right: position, indentation, language, terminal button.
- Launching with nothing to restore shows recent projects. Closing the last tab leaves an empty pane with shortcut hints. Closing the last window quits.
- Quitting restores windows, tabs, splits, cursors and unsaved untitled files. Terminals start fresh.

## Tabs

- Safari-style: equal widths, close button on the left on hover, a dot for unsaved edits, scrolling when full. Clashing names show their folder (`parser/mod.rs`). Drag to reorder or move, middle-click to close, no pinning.
- One click in the tree opens a temporary tab (italic). Editing it, or double-clicking the tab or file, keeps it.
- ⌘T opens an untitled file with the file finder over it. ⌘W closes, ⇧⌘T reopens, ⌘1 to ⌘8 pick a tab and ⌘9 the last. In the terminal panel these act on terminals.

## File tree

- Accent-coloured folder icons, official full-colour logos for files where they exist, SF Symbols otherwise. Row height follows the system setting.
- Coloured git letters, a dot on folders with changes, and red error markers; all white on the selected row. No warnings.
- Follows the active file, folders first, single-child folders not merged. Files and folders Git ignores are dimmed, and left out of finder and search. Hidden ones are not dimmed. Links to folders open like folders, but finder and search do not follow them.
- Create, rename, move, duplicate, reveal in Finder, move to Trash.
- Slashes in a name lead into folders, for new files and folders and for renaming: `a/b/c.ext` puts `c.ext` into `a/b`, and makes the folders that are missing. `..` goes up, but never out of the project. With a slash at the end, a new file becomes a folder, and a file that is renamed moves into that folder. Nothing is overwritten.

## Editing

- Conventional editing with Zed's shortcuts, including its multiple-cursor set (⌘D, ⇧⌘L, ⌥-click, ⌥⌘↑/↓). ⌃⌘→ and ⌃⌘← (or ⌃⇧→ and ⌃⇧←) expand the selection to the syntax around it and shrink it again; ⌃⌘↓ and ⌃⌘↑ select the next and previous sibling.
- ⌥← and ⌥→ stop at the parts of names: `parse`, `HTTP` and `Response` in `parseHTTPResponse`, `snake` and `case` in `snake_case`. ⇧ selects and ⌥⌫ and ⌥⌦ delete up to the same places. Numbers like `0xFF` and `1_000` are one part. A double-click selects the whole name.
- A held key repeats as fast as macOS is set to repeat it.
- Cursor: 2 pt accent bar that glides on every move, travels steadily while a key repeats, sticks to the pointer while dragging, and blinks only at rest. Dragging always selects. Selections have rounded corners.
- Gutter: git bar, line number, then a fold arrow on hover. Deleted lines are a red triangle.
- Highlights the current line, matching bracket, and other uses of the symbol or selected word. Faint indent guides; spaces and tabs shown only inside a selection. No ruler or coloured brackets in code.
- Code and plain text scroll sideways; Markdown, LaTeX and Typst wrap. ⌥Z switches. Lines break between words, and after hyphens, slashes and commas in long ones, but not inside `don't`, `3.14`, `e.g.` or `snake_case`, nor after an opening quote or bracket. A word that just fits stays, and the space after it hangs over the edge.
- ⌘← and ⌘→ go to the start and end of the row in a wrapped line. Pressed again, they go to those of the whole line. ⌘⌫ and ⌘⌦ always delete to the start and end of the whole line, with what is selected; at its edge, they join it with the line there.
- Scrolls past the end until the last line is mid-window. Three lines stay visible around the cursor. No pinned headers.
- Closes brackets, quotes and tags; wraps selections; continues comments and lists. Saving trims trailing spaces and ends with a newline. 4 spaces unless the file, `.editorconfig` or what the formatter wrote says otherwise.
- SF Mono 14 pt on 20 pt lines, ⌘+ and ⌘− to change. Xcode's default light and dark colours, following the system.

## Saving

- Saves on focus change, tab switch and ⌘S, formatting each time through the language server only. If it cannot format, the file saves unchanged. ⌥⌘S saves without formatting. Edit > Format File (⇧⌘I) formats without saving, even when a language is set not to format on save. It is dimmed when nothing can format the file.
- Clean files reload silently when changed on disk. With unsaved edits, Pluto asks which to keep. Deleted files keep a struck-through tab.

## Finding

- File finder (⌘P): a Spotlight-like panel, recent files first, `file:line`, ⌘-Return for a split.
- Find (⌘F): a bar under the breadcrumbs with count, case, word and mode controls, and a button (or ⌥⌘F) for replace. A regular expression that takes long is searched for in the background, and given up after 10 seconds with a note.
- Project search (⇧⌘F): editable excerpts in one tab per window, which ⇧⌘F goes back to with its query, or searches again for the selected text. Include and exclude filters, searching as you type if fast enough. Leaving the tab or ⌘S saves every changed file; undo spans files.
- In every list of excerpts, clicking a file's name opens it at its first result, and clicking a line's number opens it at that line. The arrow beside a name hides that file's results, with ⌥ those of all files, and so do Fold and Fold All. Hidden results are still replaced. Going to one shows its file again, and a new search shows all of them.
- Small arrows beside the first and last line shown of a file show ten more lines there. The grey line in a gap shows ten more on both sides.
- Modes in both: Text, Regex, Symbol (by kind, definitions or uses) and Pattern (`foo($A, $B)`). Pluto guesses only from clear signals (`$A`, `fn parse`, `/…/`), shows the guess, and one click overrides it. Replace works in every mode; a Pattern replacement can reuse `$A`.
- Breadcrumbs show path then symbol. They stay as they are while typing, also when the code is unfinished for a moment. Clicking a symbol lists the file's symbols.

## Serving a folder

- Right-clicking a folder in the sidebar, or the empty space below the files for the whole project, has Serve in Browser. File > Serve Project in Browser does the same for the project. The same item stops it.
- The folder is served at `http://localhost:8000`, or the next free port up to 8099, and opens in the default browser. Several folders can be served at once.
- The status bar shows the address, or how many there are. Clicking it lists them, each with Open in Browser, Copy Address and Stop Serving.
- Files are sent as they are on disk and never cached, so a reload shows the newest version. Pages do not reload by themselves. A folder shows its `index.html`, or else a list of what is in it, hidden files too.
- Pages can be asked for without their extension: `/about` shows `about.html`. A file with exactly that name comes first, and so does a folder with an `index.html`.
- Only this Mac can reach it. Requests under another name are refused, so a website cannot read the files through the browser. Links are followed only within the served folder and the project.
- It stops when the window closes, and does not start again by itself.

## Code intelligence

- Completion with a scrolling list, documentation beside it, imports added, Tab or Return to accept. After `./` and `../`, in any language, it lists the files there when the language server has nothing to offer, and choosing a folder goes on inside it. Servers that don't ask to be told of `/` are not asked, since they would list every name they know. Paths start at the file's own folder. Hover after 0.3 s: problem, type, documentation. Images inside the documentation itself, like the Baseline icons for CSS, are drawn; ones elsewhere show their alt text. It stays for half a second after the pointer leaves, and for as long as the pointer moves towards it. Signature help. Inlay hints, off by default.
- ⌘-click or F12 for definitions. Several definitions, references and the problems list open as editable excerpts. F2 rename, F8 next problem, ⇧⌘M problems, ⌘. actions. A lightbulb takes the place of the current line's number when it has a fix.
- What shows beside the text (completion, help, documentation, the formula being typed) moves with it when it scrolls, and goes away when its place is out of sight, or when another part of the window, another window or another app gets the keyboard. The formula comes back.
  - Help with a call stays beside the cursor while its arguments are typed. Inside an object, list or function in them that goes over several lines, it goes away until another call is typed.
  - Documentation goes away when the cursor moves. Esc also stops what a server hasn't answered yet.
- ⌃− and ⌃⇧−, or the arrows beside the tabs, go back and forward through the places visited in the window: files at their cursor, search results, lists and previews.
  - A jump, such as to a definition, a line or a search result, is one step, however near it is. Other moves within a file count from ten lines on. Going through matches, problems or changes is one step until something is done at one of them.
  - Places follow edits and renames. They open in the pane they were in. A closed file opens again, in the temporary tab if it was there. Deleted files and closed results are passed over.
- In the problems list, messages are in the grey line above each excerpt. The same mistake reported by two tools shows once.
- Servers on PATH are used silently. Otherwise Pluto asks once in a bar above the code, then keeps its copy updated. If a toolchain is missing it says so and installs nothing. Pluto manages its own JavaScript runtime.
- Everything about a language is in [languages.json](../languages.json): [adding a language](adding-a-language.md) explains it. The build stops at a mistake in it, and downloads the icons it names.
- Grammars and their queries are downloaded, none comes with Pluto. When a file's language is missing, Pluto asks about it in the same bar, before it asks about servers. Until then the file is plain text. If the user agrees, Pluto downloads the source from GitHub, compiles it here with Apple's compiler, tries it in a separate process, and uses it at once in every open file. Not Now holds until the user downloads it in the settings. Some grammars, such as LaTeX's and Swift's, come without their parser. Pluto then makes it with the `tree-sitter` program, and asks before it installs that one if it is not on PATH.
- Code in another language, such as a block in Markdown or a script in HTML, is asked about when it is on screen, in one question that names every missing language.
- Once a day Pluto reads the newest `languages.json` from its repository, without downloading anything it names. When a language changed there, Pluto asks about it when one of its files is open. Not Now applies to that version only. An update that fails changes nothing, and the bar says why. Updates are used from Pluto's next start. If Pluto quits unexpectedly twice in a row, it turns downloaded highlighting off until one of the grammars changes or the user turns it on in the settings. Markdown's two grammars always change together. New languages, servers and icons need a rebuild.
- What servers write for themselves, such as caches and logs, goes to `server-files` in Pluto's folder in Application Support, and not elsewhere in the home folder. Their settings are still read from there. Only what the Go, Rust and Swift tools share with the user's own builds stays in its usual place, such as downloaded packages.
- Each project folder must be trusted, exactly that folder, before servers run or remote images load.

## Snippets

- Built in for math in Markdown and LaTeX: 211 snippets from Obsidian's Latex Suite, in `Resources/math/snippets.json`. `mk` and `dm`, which start a formula, are only for Markdown. Settings > Snippets turns them all off, or changes, turns off or restores one, and adds the user's own, which work in every project. The settings keep only what is different about a built-in one.
- Per project in `.pluto/snippets.json`: VS Code's format plus fields for automatic expansion, math only, and regex triggers. No code. `LanguageTool latex-suite <the plugin’s data.json> <new file>` converts latex-suite snippets.
- Of two snippets with the same name or trigger, the project's goes before the one of the settings, and that before the built-in one.
- Extra fields: `auto` (expands without Tab), `math` (`true`, `false`, `"display"` or `"inline"`), `regex`, `word` (not in the middle of a word) and `priority`. A regex's groups are `$MATCH_1`, `$MATCH_2` and so on.
- In math, snippets stay out of commands typed by hand, and in Markdown a letter typed after a finished command gets a space first (`\alpha` then `x`).
- Built in: Emmet in HTML, CSS, SCSS and TSX (never automatic); fractions, Tab out of brackets and matrix shortcuts in math; a rendered popup while typing math. It is attached to the formula and scrolls with it: above, or else below or beside it, never over it. Where there is little room it shrinks, to half its size at most, and then goes away. A formula too tall for it scrolls by itself to the part being typed, and can be scrolled by hand. Otherwise clicks and scrolling go through it.

## Markdown, LaTeX and Typst

- Markdown text has no syntax colours, headings included, and its own characters, such as `#` and `**`, are a little dimmer than the text. Links keep theirs, and so does the code inside code blocks.
- Live Markdown, on by default with a menu item for plain source: styled source first, then hiding syntax away from the cursor with math and images drawn in place. Prose is in the system's sans serif font, San Francisco. Everything ends 24 pt before the right edge, clear of the scroll bar. Code and formulas stay monospaced. Tables are drawn as tables, with sans serif contents. Pluto finds bold and italic text itself, by CommonMark's rules, because the grammar misses some of it. Math syntax itself is not hidden, and its brackets are not coloured. Math and code blocks are highlighted with their own language's grammar.
- What the cursor touches shows its source: one bold word, one formula, or the whole line for headings, pictures and display math. A table shows its source, monospaced, while the cursor is in it, and a click on a cell puts the cursor in that cell's source. A click on a formula puts it at the end of its LaTeX, or of the row that is about as far down in one with several. View > Live Markdown switches one file, and is remembered with its tab. ⌘-click follows links.
- Lists: •, ◦ and ▪ by level, with wrapped lines starting where the text does. Numbers stay as typed. Only touching a marker shows its source. A click on a checkbox ticks it, which ⌘Z undoes; done items look like the others.
- Quotes: grey text beside a 3 pt bar. GitHub's five alerts have a coloured bar and title. So do Obsidian's callouts, whose title can be written after the kind, with Markdown and formulas in it: `[!note] Prerequisites`. Obsidian's other kinds take the nearest of the five colours, `quote` is grey, and unknown ones look like a note. Its signs for folding, `[!note]-` and `[!note]+`, are hidden and fold nothing. `>` shows only on the cursor's line. `---` is a line across the text.
- Code blocks have a soft rounded background, and their ``` lines are empty unless the cursor is in the block. A block of `math` is drawn as a formula.
- Footnotes are small raised numbers, counted in the order they are mentioned. ⌘-click goes to the note and back, and a link to `#a-heading` goes there. A block is named by `^some-name` at its end or in a paragraph below it, which is dimmed, and a link to `#^some-name` goes to its start. Reference links look like any other, and the lines with their addresses are dimmed.
- HTML: `p`, `div`, `center`, `h1` to `h6`, `img` with its size, `a`, `br`, `hr`, `b`, `strong`, `i`, `em`, `s`, `del`, `u`, `ins`, `code`, `samp`, `kbd`, `sup`, `sub`, `details` and simple tables are drawn, with `align`, which also moves the Markdown between the tags: text, headings, pictures and tables, but not lists, quotes and code. Table cells can be merged, and a table can have blank lines in it, with Markdown in its cells. Pictures in cells get smaller with their column. Details start open and fold with their triangle; what is folded opens when the cursor goes inside. Comments are dimmed. Tags that Pluto doesn't draw stay as highlighted source where they stand, while what is around them is drawn.
- Formulas are drawn by SwaTex. Equations are not numbered, except by `\tag`.
- Images show alt text as a centred grey caption that may contain inline Markdown. ⌘-click follows the links in it.
- Markdown has no preview: live Markdown shows everything itself.
- LaTeX: highlighting, language server and math features. No preview.
- SVG: preview with the same shortcuts, drawn by WebKit as in a browser and redrawn as you type, saved or not. It has its own size, or gets smaller to fit, and ⌘+, ⌘−, ⌘0 and pinching zoom it. Light squares behind it show what is transparent. Animations play, but scripts don't run and nothing outside the file loads, so it needs no trust. While there is a mistake, the last good drawing stays, with the error above it.
- Typst: preview as you type, as a tab (⇧⌘V) or split (⌥⌘V): one column of PDF pages, made by tinymist from what is typed, saved or not, and shown by macOS. White pages, fit to width; ⌘+, ⌘− and ⌘0 zoom the preview that has the focus. It uses the project's main file, set by right-clicking a file in the tree. When it does not compile, the last good pages stay, with the error above them. Export (⇧⌘E) through the `typst` command to PDF, SVG or PNG, with its options in the save dialog. Pictures are one file per page, numbered unless there is only one. HTML once stable. Warn if the two versions differ.

## Terminal

- SwiftTerm, on trial since December 2026 in place of Ghostty, which draws the icons of Nerd Fonts but makes the app larger. A panel under the panes, ⌃` to toggle, ⇧Esc to expand and shrink, also from the code while the panel shows, no splits. Named after the running command.
- Editor font and colours, 10,000 lines of history, no bell. ⌘-click opens paths in Pluto. Asks before closing a running command. ⌘K clears, ⌘↑ and ⌘↓ go from prompt to prompt. Programs can put text on the clipboard but not read it.

## Git

- Everything about Git comes from the installed `git`. Without it there are no letters, gutter marks or branches.
- Gutter compares with the last commit. Clicking a mark, or ⌘' with the cursor there, shows the change in the text as Zed does: the old lines in red above the new ones in green, with the words that differ marked when up to five lines were replaced by as many. The coloured block starts at the mark in the gutter, with square corners there and round ones at the far end. Old lines can be selected and copied, not edited, and have no numbers. The change under the pointer, or else the one with the cursor, has buttons to revert it and to go to the next or previous one. ⇧⌘' shows all, Escape hides them, and ⌘F8 and ⇧⌘F8 go to the next and previous change. There is no staging. Commits are noticed in worktrees and in folders inside a larger repository too.
- The status bar's branch opens a menu that lists local and remote branches and can create one. Remote branches that also exist locally are left out. It runs the installed `git switch` and never stashes or discards; when git refuses, its reason is shown.
- Hooks, filters and other programs that a repository's own settings name run only in a trusted project. Until then, changes inside submodules are not looked for.

## Other files and windows

- Images and PDFs in a viewer, PDFs with every page; other binaries in a read-only hex viewer modelled on hexyl. All of them follow the file when it changes, moves or is deleted. Above about 10 MB, plain text only.
- Bare windows have tabs, splits, highlighting, find and snippets, but no sidebar, project search or servers.

## Settings and command line

- A settings window. General: theme, font size, inlay hints, and whether Pluto looks for highlighting updates. Languages: extensions, server path, options and on/off, format on save, and the state of its highlighting with a button to download or update it.
- Stored in macOS's preferences for Pluto. There is no settings file to edit. Everything else is set in the source.
- `pluto <folder>`, `pluto <file>:22`, `--wait`. Installed to `~/.local/bin/pluto`, offering to open the shell's rc file if that is not on PATH.

## Languages

Rust, Go, TypeScript, TSX, JavaScript, Python, C, HTML, XML with SVG, property lists, Atom and RSS, CSS, SCSS, SQL, Markdown, JSON, JSONC, TOML, YAML, LaTeX, Typst, Swift, Bash, Makefiles, diffs, and Git's own files: ignore, attributes, config, commit messages and rebase lists.

JSON is strict. JSONC allows comments and trailing commas, and is also used for files that allow them in spite of their name, such as `tsconfig.json`, `bun.lock` and what is in `.vscode`. Makefiles are always indented with tabs, since they do not work otherwise. Diffs, also the one in the message of `git commit -v`, have added lines in green and deleted ones in red. Saving never trims their spaces, since a patch would no longer apply.

Servers, which may be several for one language:

| Language | Completion, types and errors | Linting | Formatting |
| --- | --- | --- | --- |
| Rust | rust-analyzer | rust-analyzer | rust-analyzer |
| Go | gopls | gopls | gopls |
| TypeScript, TSX, JavaScript | TypeScript 7 | oxlint | oxfmt |
| Python | ty | ruff | ruff |
| C | clangd | clangd | clangd |
| Swift | sourcekit-lsp | | sourcekit-lsp |
| HTML | superhtml | superhtml | superhtml |
| CSS, SCSS, JSON, JSONC | VS Code's servers | | oxfmt |
| YAML | yaml-language-server | | oxfmt |
| TOML | tombi | | oxfmt |
| Markdown | marksman | | oxfmt |
| LaTeX | texlab | | texlab |
| Typst | tinymist | | tinymist |
| Bash | bash-language-server | shellcheck | shfmt |
| SQL, Makefiles, diffs, Git's files | | | |

superhtml always indents with tabs. texlab formats only when `latexindent` is installed. marksman resolves links between files only in a project that uses git or has a `.marksman.toml`. CSS and JSON come from the `vscode-langservers-extracted` package. bash-language-server runs shellcheck and shfmt itself, so Pluto offers those with it and starts it again once they are installed. Zsh files only have an icon.

A file whose name does not say its language gets it from the program after `#!` on its first line: when it opens, when Return ends that line, and when it is saved. A language picked in the status bar stays, also after closing the file or quitting. It goes along when the file is renamed or moved, unless the new name says another language. Picking the language the file would have had anyway makes Pluto forget the choice.

To try the servers Pluto downloads: run `testDownloading`, then the `testOwn…` tests, with `PLUTO_DOWNLOADS` set to an empty folder and `PLUTO_KINDS` naming the servers.

## Logs

- In `~/Library/Logs/Pluto`: one per crash, of which the last 20 stay, and one per language server from its last start. Nothing is sent anywhere.
- A crash log has the reason, the last 200 steps (commands, clicks, tabs, windows and servers, with where the selections were) and the calls that led there. File paths are in it, but what is typed is not. The steps are only kept in memory until something goes wrong. macOS still makes its own report.
- Exceptions that macOS catches, so that Pluto goes on, are logged the same way. One that ends Pluto is in the log of that crash, with its message and where it was thrown.
- `scripts/crash.sh` shows the newest one with lines of the source. `scripts/build-app.sh` keeps the symbols of the last ten builds in `build/symbols` for it.

## Build order

1. Text prototype (ADR-0003). Done: a fork of CodeEditTextView.
2. Editing, files, search and saving. Built.
3. Code intelligence and snippets. Built.
4. Terminal, Typst preview, live Markdown, settings, branch switcher and the `pluto` command. Built.

## Tests

`scripts/test.sh` runs everything, and needs only Apple’s Command Line Tools: the tests use Swift Testing, as XCTest comes with Xcode. Every test of the app runs in a process of its own. GitHub runs it on the `xcode-27` runner for every push and pull request (`.github/workflows/tests.yml`), with the newest Xcode 27 there, `rust-analyzer` from rustup, and the grammars, icons and Rust packages cached. It first downloads the languages and icons in `languages.json` to `build`, and later only what changed there.

## Bundled components

- SwiftTerm 1.99.6, a normal dependency. The shell integration in `Resources/terminal` was made for Ghostty and works with it as well.
- SwaTex 0.6.0, a normal dependency that brings KaTeX's fonts.

The `testRealTypst…` tests try preview and export against the real programs when `PLUTO_TINYMIST` and `PLUTO_TYPST` name them.
