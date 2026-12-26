---
status: accepted
---

# Build on a fork of CodeEditTextView

Pluto's editor is a fork of CodeEditTextView (MIT), the text view underneath CodeEditSourceEditor. We write the gutter, find, completion and highlighting ourselves. A prototype, not kept in the repository, tested multiple cursors, folding, undo, a 10 MB file, excerpts from many files, inline math and Neovim's queries. The text view met every requirement after about 120 changed lines, kept in `CodeEditTextView.patch` against commit `d7ac3f1` (0.12.1).

The fork is needed, not optional. Unpatched, undo loses all but one cursor, only the first moved cursor is redrawn, folds drift when edits land on both sides, typing at both ends of a 10 MB file takes 1.7 s, and nothing inline can be taller than its line.

## Considered options

- **CodeEditSourceEditor**, the original plan: its highlighting comes from a 1.4 GB language bundle without LaTeX or Typst, which we were replacing anyway, and its interface is not the one we designed. It stays useful as a reference for folding and find.
- **STTextView**: GPLv3 or paid, while Pluto's source will be public. Not tried, since CodeEditTextView passed.
- **Our own text view**: only if the fork becomes a burden.

## Consequences

- We maintain the fork. The fixes could be offered upstream.
- Text must be loaded with `setTextStorage`. Passing it to the initialiser lays out every line and hangs on large files.
