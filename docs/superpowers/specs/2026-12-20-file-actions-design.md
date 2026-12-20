# File Tree, Revert and Found Accounts Design

Status: **asked for** on 2026-12-20. Items marked *(proposed)* are details Claude chose while writing this down.

## The file tree

- One click selects, a double click or Return opens and gives the code the keyboard. A click on the arrow, or a double click, opens a folder. ⌘ and ⇧ select several. In Changes one click still shows the changes *(proposed)*, because that is what the list is for.
- `.idea` and `.vscode` are not shown. Changes in them are still listed under Changes, so nothing is committed unseen *(proposed)*.
- ⌘1 shows where the open file is: it opens the folders around it, selects it and puts it in the middle. Changes are at ⌥⌘1.
- The context menu works on all selected rows: Open, Add to Claude, Git Add, Revert, Show Git History, Copy Path, Delete. Files in conflict cannot be added there, as `git add` would mark them as resolved *(proposed)*.
- ⌘⌫ deletes what is selected, after a question; in the code, the open file. Everything goes to the Trash *(proposed)*. It is no menu item, because text fields and the chat use the same keys.

## Revert

⌘R is about what is selected at the left, or the open file when nothing is or the left pane is closed. One file shows its changes with Revert below; several show the list. ⇧⌘R lists every changed file with a box, with the selected ones checked. A click on a file shows its changes in a second window, which stays for the next click.

A revert always goes to the latest commit, also while the app compares with the time the project was opened *(proposed)*. A file that is not in that commit is deleted. Because this is the one action that throws work away:

- the versions that go away are first copied into one folder that goes to the Trash; when that fails, nothing is changed *(proposed)*;
- it is refused when another commit is checked out than the one shown, and during a merge or rebase.

Scripts gave up ⌘R for it: ⌥⌘R runs, ⌥⇧⌘R stops.

## Accounts that are there already

At launch, every `~/.claude-*` folder with a `.claude.json` becomes an account, named after the folder. One that was removed in the app stays away. A project for which nothing was chosen gets the account whose folder has conversations of it; choosing Default counts as a choice. How `~/.claude` itself is listed is in the design of 2026-12-20 for Find in Files.
