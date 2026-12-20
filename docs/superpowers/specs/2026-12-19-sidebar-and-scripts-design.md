# Sidebar, File Tree and npm Scripts Design

Status: **approved** on 2026-12-19, then changed by [terminal and chat tabs](2026-12-19-terminal-and-chat-tabs-design.md): the panel also holds the terminals, and choosing a script in the header runs it. Items marked *(proposed)* are details Claude chose while writing this down.

## Why

The left pane shows only changed files, in flat groups. Reading a change often needs a look at a file next to it, and running the project means typing in the terminal. WebStorm has both at hand.

```
● ● ● [coffee-shop ▾][⎇ main ▾]   …   [dev ▾] [⟳] [■]
┌──┬──────────────┬──────────────────┬───────────────┐
│📁│ npm          │ src/cart.ts      │ Chat|Terminal │
│± │ coffee-shop  │  diff …          │               │
│⬢ │  ● dev       │                  │               │
│  │    build     ├──────────────────┤               │
│  │    test      │ dev × │ test ×   │               │
│  │              │ ready on :3000   │               │
└──┴──────────────┴──────────────────┴───────────────┘
```

## What it does

**Icons**, always visible at the left edge: Files, Changes, npm Scripts. A click shows that list; a click on the shown one hides the pane. The choice is remembered. npm shows only when the repository has a `package.json` with scripts. Shortcuts ⌥⌘1, ⌘1, ⌥⌘2. *(proposed)*

**Files**: the whole project as a folder tree, without what git ignores and without deleted files. Changed files have their letter, folders with changes inside are colored. A changed file opens as its diff, another one in Full File mode. Expanded folders are remembered per project.

**Changes**: the same kind of tree, all folders open, with the number of files in each. Every folder has its own row, as in Files: only the files are filtered, folders are never joined (asked for by the user). Folders come before files in both trees, and next/previous file follows the order on screen. *(proposed)*

**npm Scripts**: the scripts of every `package.json`, by package, in the file's order. npm, yarn, pnpm or bun is chosen by `packageManager` or the lock file nearest to the package.
- A click runs a script *(a double click since 2026-12-20)*. One on a running one only shows its output, so that a stray click never ends a dev server. *(proposed)*
- A running script has a green dot.

**Run panel**, below the code: one tab per script, a real terminal with colors and input. × on a tab stops the script and closes it. The panel can be hidden (⌥⌘J) while scripts go on. A script that ended keeps its output and shows its exit code.

**Header, right**: the chosen script, Run or Restart (⌘R), Stop (⇧⌘R). The name opens the history: every script run in this project, latest first, typed to filter, with Remove in the context menu. Choosing one does not run it. The history is kept per project, 30 entries. Hidden until a script was run or chosen.

**Ending**: Stop sends SIGINT, SIGTERM after 2 seconds, SIGKILL after that, to the script's process group. Closing the window or quitting asks while a script runs, then ends it. Switching the branch does not ask because of a script: dev servers follow the files.

## Not included

Debugging, run configurations with arguments, other task runners, editing `package.json`, renaming or making files.

## Approaches

| Choice | Result |
|---|---|
| Output as a tab beside Chat and Terminal | Smaller, but hides the chat |
| **Output below the code** | **Chosen by the user.** Log, diff and chat together, as in WebStorm |
| Type the command into the existing terminal | No state, no restart, mixes with the user's shell |
| `NSOutlineView` with one object per file | 100,000 objects for a large repository |
| **One table view with the visible rows, computed from a compact list of paths** | **Chosen.** Memory is the paths alone, and the three lists share one view |

## Measured results

Release build, 100,000 files in 1,000 packages, in a test program, which starts about 16 MB above the app, on a locked screen:

| What | Figure |
|---|---|
| Memory with Changes shown / with Files shown / after a change | 109 / 118 / 128 MB |
| Files on screen after the click | 0.7 s |
| Opening a folder, also with 3,000 rows open | 2 to 3 ms |
| A new file in the tree | 1.0 s after it was written |
| Processor time in 20 idle seconds | 0.015 s |

## Limits

- 100,000 files: the app stays within 150 MB, and nothing runs while idle. The list of all files is read only while Files is shown.
- A script runs with the login shell's environment, as the chat does, without a shell in between, so a script name is never read as a command.
