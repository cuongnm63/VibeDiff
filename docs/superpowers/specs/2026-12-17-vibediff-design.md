# VibeDiff Design

Status: **approved** on 2026-12-17.

Items marked *(proposed)* were chosen by Claude and approved together with this document.

## Why

Claude Code writes the code; the user only reviews it. WebStorm is far too heavy for that. VibeDiff is a macOS app that runs `claude` and shows what it just changed, using little RAM.

## Screen

```
┌ coffee-shop ────── [Uncommitted ▾] ── [Unified | Split | Full file] ┐
├ Changes (3) ───┬ src/auth/login.ts   +12 −4 ──┬ Terminal ───────────┤
│ src/auth       │ 10   10    const user = ...  │ ~/coffee-shop       │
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
- Use `--no-ext-diff --no-textconv`, turn off `core.fsmonitor`, point `core.hooksPath` at `/dev/null` and keep git from writing the copied index, so that reading a repository runs none of its hooks, outside diff programs or text converters. Programs that git needs for the reading itself can still run if `.git/config` names them: a clean filter (`filter.<name>.clean` or `.process`, as Git LFS uses it) runs in `git diff`, as it does in `git status`, and in a partial clone so does what git uses to download a missing file version. Cloning a repository does not bring such settings along; a folder copied together with its `.git` does.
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

## Measured results

Version 1.0.0, release build, measured on 2026-12-17 and 2026-12-18 on an 8-core Apple silicon Mac with a Retina display and macOS 27.3. The window was 1920 x 961 points, the code pane 1198 x 889. Test file: 10,000 lines of TypeScript, 505 KB, 15% of the lines changed. That is close to the largest file that still gets syntax colors, so it is a hard case. The screen was locked during most runs; the code pane still draws then, the terminal pane does not.

| What | Figure | Target | How |
|---|---|---|---|
| RAM with the 10,000-line file open, each mode | 95–96 MB, 125 MB for a moment while opening | ≤ 150 MB | real app, `footprint` |
| The same after 25 edits to it | 96–123 MB, highest 140 MB | ≤ 150 MB | real app, `footprint` |
| RAM after scrolling through all of it | 133 MB, 117 MB three seconds later (unified); 107 (split); 104 (full file) | ≤ 150 MB | test process with the same window, since the real app cannot be scrolled from outside |
| RAM over 30 minutes and 100 files, three edits each | 35 MB before the first file, 44 MB after the 100th, list empty; single readings with an empty list in between reached 60 MB; the first file took 57 MB at the start and again at the end; highest 117 MB | at most 20 MB more | real app, `footprint` |
| Memory leaks after those 30 minutes | 0 | – | real app, `leaks` |
| From saved to on screen, small file (40 saves) | median 474 ms, slowest 762 ms | ≤ 1 second | real app; a script saves the file and reads the window's picture until it changes |
| The same, 10,000 lines, unified / split (25 saves each) | median 485 / 488 ms, slowest 765 / 713 ms | ≤ 1 second | as above |
| Drawing a full pane while scrolling through all rows, unified / split / full file | 95th percentile 3.3 / 3.7 / 2.8 ms, slowest 5.0 / 6.0 / 4.6 ms | ≤ 8 ms | test process, time of `draw` into a Retina bitmap |
| Drawing a full pane at 100 random places | slowest 6.7 / 6.9 / 6.0 ms | ≤ 8 ms | as above |
| CPU time in 120 quiet seconds | 0.00 s with no file shown, 0.01 s with one | about 0% | real app, `ps` |

- **Stricter drawing times.** Timing AppKit's whole `cacheDisplay`, which also creates a 17 MB bitmap for every frame, gives at most 7.8 ms in unified and full file mode. In split mode 1 of 2,169 scrolling frames took 10.5 ms, and jumps to random places took 7.6 ms (median) to 10.6 ms. In the slow frames `draw` itself took its usual 4 to 5 ms. They come back about every 180 full pages of new text, at different lines, and are not caused by waiting for the processor or by more page faults. What AppKit does in them was not found.
- **No growth over time.** With the list empty, RAM moved between 44 and 60 MB from the first file to the last, depending on whether macOS still kept a spare bitmap of the code pane (16.5 MB). The memory the app really uses was 17 MB at the end of the run.
- **Hidden windows.** When the window cannot be seen, macOS slows the app down after about 30 seconds (App Nap), and an update then takes up to 2.2 seconds. The times above are with that turned off by a launch argument, as it is for a visible window.
- **Found while measuring.** The header and the background of the code pane each kept a bitmap of the whole pane. Without them the 10,000-line file takes 95 MB instead of 121, and the highest value while opening it is 125 MB instead of 158.
