# Pluto

A personal, opinionated code editor for macOS. It has a fixed set of built-in tools and no plugins.

## Language

### Windows and layout

**Project**:
The folder a window has open. A window has at most one.
_Avoid_: Workspace, worktree, root

**Bare window**:
A window showing files without a project.
_Avoid_: Scratch window, single-file mode

**Pane**:
One side of a split, holding its own tabs.
_Avoid_: Editor group, column, split (as a noun)

**Tab**:
An open item inside a pane: a file, a preview, a project search or the problems list.
_Avoid_: Buffer, document

**Terminal panel**:
The area at the bottom of a window that holds its terminals. It is not a pane and holds no tabs.
_Avoid_: Console, dock

**Trusted project**:
A project the user has allowed to run language servers. Trust applies to that exact folder, never to its parents or children.
_Avoid_: Safe folder, trusted workspace

**Served folder**:
A folder of the project that Pluto's own web server shows in the browser, to this Mac only.
_Avoid_: Server (that is a language server), site, localhost

**Temporary tab**:
The one tab in a pane that is reused as files are browsed, until its file is edited or it is deliberately kept.
_Avoid_: Preview tab

**Status bar**:
The strip at the bottom of a window showing the state of the project and active file.
_Avoid_: Footer

### Content

**Language**:
Everything Pluto knows about one kind of file: its extensions, grammar, queries, icon and language servers. Supporting a new kind of file means adding a language.
_Avoid_: Language extension, language plugin, file type

**Preview**:
What a Typst or SVG file looks like, shown in its own tab: pages as they will be printed, or the drawing.
_Avoid_: Output, render

**Live Markdown**:
Editing a Markdown file with its formatting shown in place, where syntax appears only around the cursor. Distinct from a preview, which is separate, read-only and only for Typst and SVG.
_Avoid_: Live preview, WYSIWYG

**Main file**:
The Typst file a project's preview is compiled from, whichever of its files is being edited.
_Avoid_: Root file, entry point

**Excerpt**:
An editable portion of a file shown among portions of other files. Editing an excerpt edits the file itself.
_Avoid_: Snippet, search result

**Problems list**:
The tab showing every error and warning reported across a project.
_Avoid_: Diagnostics panel, issues

**Git gutter**:
The markers beside a file's lines showing how it differs from the last commit.
_Avoid_: Diff view, git view
