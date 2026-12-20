# Find in Files, Switcher and Commit Window Design

Status: **asked for** on 2026-12-20, with WebStorm as the model. Items marked *(proposed)* are details Claude chose while writing this down.

## Find in Files (⇧⌘F)

One panel in the middle of the window, from top to bottom:

- the number of matches, and File mask: `*.ts, !*.test.ts`, with `*`, `?` and `!` for what is left out;
- the text, with Match Case (⌥C), Words (⌥W) and Regex (⌥X);
- In Project or Directory; Directory begins with the folder of the open file *(proposed)*;
- the results: first up to 8 files whose name has the text *(proposed)*, then every line with its file and number at the right;
- the file around the chosen line, with all matches marked;
- Open File.

↑ and ↓ choose, Return or a double click opens, one click only shows the preview, Esc closes. Text selected in the code is what is searched for first. Case counts only with Match Case on.

`git grep` does the search, with `-P` for a regular expression and pathspecs for mask and folder, so what git ignores is left out. WebStorm also has replacing, other scopes, a filter for comments and a tool window for the results: left out, the app does not edit code.

## Switcher (⌃⇥)

Lists the open files while ⌃ is held, the last one first. ⇥ and the arrows move, with ⇧ upwards; letting go of ⌃ opens the chosen one, so one short press goes back to the last file. ⌫ closes a file, Esc gives up. The window sees the keys before the view with the keyboard does, so it also works from a terminal *(proposed)*. A pull request is not in the list.

## A commit

A double click on a commit in the git log, or Show Changes in its menu, opens a window with the message, the files and the changes of the chosen file. A click on a file below the log still opens it in a tab.

## Where a link leads

The line gets the caret and a light band instead of a yellow one. In `api.chat.send`, every name leads to its own place: objects are followed through the files that they come from. When it cannot be told what the owner is, functions in objects are found by name, like methods of classes.

## Model and mode

The model and the permission mode that were chosen last, in any chat, are sent to every new one, before its first message. An account that does not have the model keeps its own, without a warning *(proposed)*. A mode that skips questions is never stored or sent.

## The main account

`~/.claude` is listed as Main when it has a `.claude.json`, which is there once it was named in `CLAUDE_CONFIG_DIR`. Claude Code keeps the login for that apart from the one without the variable. Main then takes the place of Default, also for projects that had Default.

## Names that nothing uses

Asked for on 2026-12-20, as in WebStorm. The name of a function, class, type, method or constant at the top of a file is gray when nothing uses it. Constants count as well, and an exported one says how many places use it; one that stays in its file says nothing above it *(proposed)*, as every line would get a gap.

The search goes by names, so it can miss a use. A name therefore stays as it is *(proposed)* when a file imports it or passes it on, when it is a default export or is exported under another name, when some `.name` is used in another file, when the class inherits from another one, for exports that Next.js and Remix look for, and in `.d.ts`, `*.config.*` and `*.stories.*` files.

The list of usages shows colored code with the name in bold. No row is marked until the pointer or an arrow key goes to it.

## Colors instead of letters

The state of a file is its color alone, in every list; the tooltip and VoiceOver still say it.

## Branches in folders

The git log and the branch button put `feature/cart` as `cart` into a folder `feature` (`BranchFolder`). Folders come first, then branches, each from A to Z. While something is typed, the list of the button shows full names instead, the latest first *(proposed)*. Folders are closed, except for that of the current branch *(proposed)*, and stay as they were left while the window is open.

## Authors

Next to the field of the git log are two filters, for a branch and for an author. Each opens a list that typing filters: the branches in their folders, and who committed, from A to Z, among the latest 20,000 commits of all branches *(proposed)*. Both count together. The branches stay at the left as well, for what can be done with them, and follow the filter *(proposed)*; the authors are no longer there. The lines between commits are left out then, as for a search.
