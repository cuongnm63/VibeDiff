# VibeDiff Design

Status: **approved** on 2026-12-17.

Items marked *(proposed)* were chosen by Claude and approved together with this document.

## Why

Claude Code writes the code; the user only reviews it. WebStorm is far too heavy for that. VibeDiff is a macOS app that runs `claude` and shows what it just changed, using little RAM.

## Screen

```
┌ my-store-web ───── [Uncommitted ▾] ── [Unified | Split | Full file] ┐
├ Changes (3) ───┬ src/auth/login.ts   +12 −4 ──┬ Terminal ───────────┤
│ src/auth       │ 10   10    const user = ...  │ ~/my-store-web      │
│  M login.ts    │ 11       - if (a) {          │ $ claude            │
│  A token.ts    │      11  + if (a && b) {     │ > fix the login bug │
│ src/ui         │ ⋯ 48 unchanged lines ⋯       │ ...                 │
│  D old.scss    │ 60   60    return user       │                     │
└────────────────┴──────────────────────────────┴─────────────────────┘
```

All three panes are resizable. The left pane and the terminal can be hidden.

## In the first version

**Project**
- Open a folder with ⌘O, drag and drop, the recent list, or `open -a VibeDiff <folder>`.
- One git repository per window; several windows can be open. *(proposed)*
- A folder that is not a git repository still gets a terminal, and the left pane asks for a repository. The same applies to a parent folder holding several repositories: open each one separately. *(proposed)*

**Left: changed files**
- Modified, added, deleted and renamed files, plus new files not yet added to git. Files in `.gitignore` are skipped.
- Updates by itself when Claude edits files; there is no refresh button to press.
- Choice of comparison baseline: *(proposed)*
  - **Uncommitted** (default): against the latest commit.
  - **Since opened**: against the commit at the time the project was opened, so changes stay reviewable after Claude commits them.

**Middle: code, read-only**
- Three modes: unified diff, split diff, full file.
- Unchanged sections are folded; click to expand.
- Within a changed line, the text that differs is highlighted more strongly.
- Syntax colors for JS, JSX, TS, TSX, CSS, SCSS and JSON. Other files show as plain text.
- Select, copy, find in file (⌘F).
- When the open file changes, the scroll position is kept.

**Search in project** (⇧⌘F): plain text search; clicking a result opens the file in full file mode.

**Right: terminal**
- Opens the default shell in the project folder and runs `claude`. Quitting `claude` leaves the shell.
- Closing a window while a command is still running asks first.

**Shortcuts** *(proposed)*

| Keys | Action |
|---|---|
| ⌥↓ / ⌥↑ | next / previous change, continuing into the next file |
| ⌘] / ⌘[ | next / previous file |
| ⌘1 / ⌘2 / ⌘3 | focus the file list / code / terminal |

Follows the system light or dark appearance. Uses JetBrains Mono when installed, otherwise SF Mono. *(proposed)*

All interface text is in English.

## Not doing

- Editing, completion, error checking, Go to definition, project indexing. These are what make an IDE heavy.
- Commit, stage or revert from the interface. Ask Claude or use the terminal.
- Windows, Linux, App Store.

Later, if needed: full project tree, quick open by name, marking files as viewed, sending selected lines to Claude.

**It is a failure** if the app has every feature but is heavy, stutters while scrolling, or breaks `claude`.

## Success criteria

| Measure | Target |
|---|---|
| RAM of the app itself (`footprint`), one project, diff of a 10,000-line file, after scrolling through all of it | ≤ 150 MB |
| From file saved to shown on screen | ≤ 1 second |
| Drawing time per frame while scrolling a 10,000-line file | ≤ 8 ms |
| CPU when nothing changes and the terminal is quiet | about 0% |

The RAM of `claude` is not counted: it is a separate process.

## Approaches

| Code pane | Verdict |
|---|---|
| **Custom AppKit drawing, read-only** | **Chosen.** Lightest. Diff, selection, copy and find must be built |
| Embedded Monaco | Fastest to finish, but needs an extra WebKit process, against the low-RAM goal |
| Swift editor library | Carries editing features that are not needed; one has had reports of slowness on large files |

Rust with GPUI was rejected: cross-platform is not needed, and no ready-made terminal component was found.

## How it is built

A Swift package with a Makefile and no Xcode project, buildable with Command Line Tools alone. Requires macOS 26 and Apple silicon.

| Part | Responsibility |
|---|---|
| `VibeDiffCore` | Logic without UI, tested: git output, diff rows, syntax colors |
| `VibeDiff` | Windows, file list, code pane, terminal |

Libraries: SwiftTerm for the terminal and tree-sitter for syntax colors. The C sources of the grammars are copied into the repository at pinned versions, with their licenses.

**Data flow:** FSEvents reports a change → wait about 0.3 seconds to group changes → run `git` in the background → update the list, and the open file if it changed. Only one run at a time; new changes queue exactly one more run.

**Constraints**
- Every git command runs with `GIT_OPTIONAL_LOCKS=0`. Without it the app could hold `index.lock` and make Claude's own git commands fail.
- Use `--no-ext-diff --no-textconv`, so opening a repository never runs a program configured inside it.
- File list: `git diff --name-status -z -M <baseline>` plus `git ls-files --others --exclude-standard -z`. Search: `git grep --untracked`.
- Repository without commits: compare with git's empty tree.
- Ask `git rev-parse` for the real git directory, which is outside the project for a worktree. Watch `HEAD`, `index` and `refs` there; ignore the rest, and `node_modules`.
- A file can change between reading it and running the diff. If the two do not match, load again; never show a wrong diff.
- The code pane has a fixed line height and no wrapping, and lays out text only for visible lines. Only the open file's content is kept.
- Binary files and files over 2 MB show a message instead of content. Lines over 2,000 characters are cut on screen and not colored.
- An app opened from Finder lacks the terminal's PATH, so the shell runs as a login shell, using the user's own default shell (which may be fish, not only zsh).

**On errors:** when git fails, show its error text in the left pane and keep the old list. When the shell exits, the terminal offers to reopen it.

## Risks and order of work

1. **Try the two risky parts first, as throwaway code:**
   - Code pane: scroll a 10,000-line file with syntax colors and measure it against the criteria above.
   - Terminal: run `claude` in SwiftTerm; type **accented Vietnamese** with the user's own input method; add a newline in the prompt; paste several lines; resize the window. If it fails, switch to libghostty.
2. Three-pane window, opening projects, terminal, live file list.
3. Unified diff, syntax colors, shortcuts. Usable every day from here.
4. Split diff, full file, folding, search, baseline choice.
5. Measure again, make the icon, package.

**Testing:** automated tests for `VibeDiffCore` using temporary git repositories: modified, added, deleted, renamed and untracked files, file names with spaces and Vietnamese letters, no commits, worktrees. The interface is checked by running the real app.

## Left to the builder

Exact colors, how drawn lines are cached, how source files are split, the algorithm for finding differences within a line, exact library versions.

## Spike results

Measured on 2026-12-17 with a release build, a generated 10,000-line TypeScript file with syntax colors, and `claude` running in the terminal pane. Three runs:

| Measure | Target | Result |
|---|---|---|
| RAM right after scrolling through the file | ≤ 150 MB | 110–133 MB |
| RAM a few seconds later | – | 78–101 MB |
| Drawing time, 95th percentile / slowest | ≤ 8 ms | 3.1 ms / 6.7 ms |
| Parsing the file / coloring the visible lines | – | 33–40 ms / 1.4 ms |

- **Code pane:** custom AppKit drawing with tree-sitter is fast enough. Redrawing the whole visible area is the slowest case, with a median of 4.3 ms. Very long lines and horizontal scrolling were not tried.
- **Terminal:** SwiftTerm `1.99.6`. The user typed accented Vietnamese, added newlines, pasted several lines, resized the window and scrolled back, and all of it worked. Version `1.21.0` was dropped because it needs the Metal toolchain, which Command Line Tools lack.
