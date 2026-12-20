# Git History Design

Status: **asked for** on 2026-12-19: a click on a line shows who changed it, in small text like the number of usages; a git icon at the left opens the branches and the history, where a revision can be checked out, as in WebStorm's git log; right-click shows the history of the selection and of the file. Items marked *(proposed)* are details Claude chose while writing this down.

## Who wrote a line

A click on a line, or the caret coming to it with the keyboard, puts a git symbol and "Ann, 3 days ago" behind its end, with the message as its tooltip (at first it stood above the line; it was asked to move on 2026-12-20); on a line that no commit has, "Not committed yet". A removed line names who wrote it, not who removed it. A click on the text opens the commit in the log. Git is asked for that one line (`git blame -L`), so a large file costs no more, and only after the caret rested for a moment.

## The git log

The branch icon at the bottom left, above the terminal's, or ⌘9, opens a tab "Git Log" below the code, where WebStorm has it too.
- **Left:** all branches, local and remote. A click shows only the commits of one; the context menu is that of the branch button: switch, merge, rebase.
- **Middle:** the commits with the lines between them, the branches and tags at them, author and date. The field above finds a text in messages, or a commit by its number. 200 at first, more while scrolling.
- **Right:** the whole message and the files. A click on a file opens it above, as that commit changed it, in a tab such as `cart.ts @ 4ab9a54`. A merge shows what it brought to the branch it was made on. *(proposed)*

The list follows commits made elsewhere: after a change on disk, the references are compared, and only if one moved is the log read again.

**Check Out…** goes to a commit without a branch, after a question that says how to get back. **New Branch from…** starts a branch there. *(proposed)* Both use `git switch --no-overwrite-ignore`, so git refuses when work would be lost, and its reason is shown.

## History of a file and of lines

Since 2026-12-20 it opens in a window over the project's, with the changes of the chosen commit below the commits, instead of a tab. Escape closes it.

Right-click in the code: Copy, Send Selection to Claude, Show History for Selection, Show Git History. Right-click on a file in Files or Changes: Show Git History, Copy Path. Each history gets a tab of its own below the code; its latest commit is shown at once, and ↑ ↓ walk through the versions above.
- The history of a file goes on under its earlier names (`--follow`).
- The lines selected are those on disk, which may have moved since the last commit. They are looked up in it first, then `git log -L` follows them. Lines that are all new have no history, and the app says so.

## Not included

Changing history (amend, cherry-pick, revert, reset), comparing two commits or branches, a filter by author or date, stashes.
