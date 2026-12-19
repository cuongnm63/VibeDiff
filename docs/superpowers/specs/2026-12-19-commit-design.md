# Commit Design

Status: **asked for** on 2026-12-19: ⌘K shows all changed files as WebStorm does, a click shows the diff; ⇧⌘K confirms a push. Items marked *(proposed)* are details Claude chose while writing this down.

## Why

Review ends with a commit. Until now that meant the terminal or a message to Claude.

## What it does

**⌘K**, also Git > Commit… and the branch button's menu, opens the changes with a box at every file and folder, and the message below the list with the keyboard in it.
- A click on a name shows the diff in the middle, as before. A click on a box, or Space in the list, chooses. The box above the message chooses all files or none.
- Files that git does not know yet start unchecked, as in WebStorm. The user's choices stay until the file leaves the list. *(proposed)*
- Commit, or ⌘↩ in the message, commits. Commit and Push… commits and goes on as ⇧⌘K does, with its question.
- Esc or × closes; the message stays for the next time. *(proposed)*
- The list is always that of the uncommitted changes: ⌘K switches to it, and choosing Since Opened closes the message. *(proposed)*
- Not while a merge or rebase waits: those have Continue.

**What is committed:** the checked files as they are on disk, which is what the diff shows, with `git commit --only`. What else is staged stays staged. The repository's hooks run; when one refuses, its output shows, the message stays, and new files are out of the index again. A commit can be stopped at the branch button while a hook runs.

**⇧⌘K** shows the commits to push and asks; see the git actions design.

**Another project** from the list of recent ones opens in a window of its own, or brings forward the one it has.

## Not included

Single lines of a file, amending, a history of messages, an author or sign-off field. A file that git stopped tracking but that is still on disk, and a name that changes only in upper and lower case: `--only` would put the file back, so the app refuses and says what to do.
