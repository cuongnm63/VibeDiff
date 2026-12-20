# Header Navigation and Welcome Window Design

Status: **approved** on 2026-12-19. Items marked *(proposed)* are details Claude chose while writing this down.

## Why

Changing project means File › Open Recent, and the current branch is not shown at all. The header should show both and switch both, as in WebStorm. At launch the app should offer the recent projects instead of an Open panel.

## What it does

```
● ● ●  [coffee-shop ▾] [⎇ main ▾]      [Unified|Split|Full File] [Uncommitted ▾]
       ┌──────────────────────────┐
       │ cof                      │  what was typed
       │ coffee-shop              │
       │ coffee-api               │
       │ ──────────────────────── │
       │ Open Folder…             │
       └──────────────────────────┘
```

**Both dropdowns**
- Typing filters at once; there is no input field. The typed text shows at the top and the matches are marked.
- Every typed word must occur in the name or the detail; case and accents do not count, and `d` finds `đ`. Matches in the name come first. *(proposed)*
- ↑ ↓ choose, Return opens, Esc clears the text and then closes, a click outside closes.
- The current entry has a check mark; another one is selected when the list opens, so Return alone switches back. *(proposed)*
- Menu items with shortcuts: Switch Project… ⌃⌘P, Switch Branch… ⌃⌘B. *(proposed)*

**Project**
- Recent projects, latest first, by name alone; the path is in the tooltip, and beside the name only when two projects have the same one. Choosing one opens its own window, or brings it forward if it is open. The window it was chosen in goes on, and so does its Claude.
- "Open Folder…" below the list.
- The app keeps its own list of 50 projects with the time each was opened, because the system's list has no times and its length is a system setting. The system's list is taken over once. File › Open Recent shows the first 10. *(proposed)*
- A folder that is gone is grey with a Remove button. Any entry can be removed from its context menu.

**Branch**
- Always the current branch, also when Claude or the terminal changes it. Without a branch it shows the short commit. Hidden when the folder is no repository.
- Local branches by latest commit, then remote ones that have no local branch of the same name.
- Choosing one runs `git switch`; for a remote one `git switch --track`, which makes the local branch.
- When git refuses, its reason is shown. Nothing is forced or stashed.
- While Claude or a command works in the window, the app asks first.

**Welcome window**
- Shown at launch when no project is opened, when the Dock icon is clicked with no window open, and by Window › Welcome to VibeDiff (⇧⌘1).
- The same list with the path below each name and the time of the last opening, "Open Folder…", and folders can be dropped on it. It closes when a project opens.
- Closing the last project window still quits. *(Since 2026-12-20 the welcome window comes instead, and closing that quits.)*

## Not included

Making or deleting branches. Stashing. Merging, rebasing, fetching and pushing came later: see the [git actions design](2026-12-19-git-actions-design.md). Opening a project in the same window.

## Approaches

| Choice | Result |
|---|---|
| `NSMenu` with type-select | Jumps to a match but does not filter |
| `NSPopover` | Filters, but has an arrow and closes by rules of its own |
| **Borderless child panel with one list view** | **Chosen.** Looks like a dropdown, leaves the window's focus alone, and the welcome window uses the same list view |

## Safety

Until now the app only read repositories. `git switch` is the one command that changes one, so it differs from the others:
- It runs with the repository's own hooks and with the login shell's environment, because filters such as Git LFS are found through `PATH`.
- Always `--no-overwrite-ignore`: by default git replaces ignored files, such as a local `.env`, without a word.
- Commits that only a detached HEAD holds are named after the switch, with the command that keeps them.
- Never `--force`, `--discard-changes` or `--merge`.
- A name that starts with `-` is never offered, so no name can be read as an option.
- One switch at a time per window.
