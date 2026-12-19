# Git Actions Design

Status: **approved** on 2026-12-19. Items marked *(proposed)* are details Claude chose while writing this down.

## Why

The header shows the branch and can switch it. Everything else around branches still needs the terminal: bringing a branch up to date, merging it, publishing it.

## What it does

```
[⎇ feature/cart ▾]
┌───────────────────────┐
│ Fetch                 │
│ Push feature/cart…    │
│ ───────────────────── │   ┌────────────────────────────────┐
│ main                  │ → │ Switch to main                 │
│ fix/cart-total        │   │ Merge main into feature/cart   │
│ origin/main           │   │ Rebase feature/cart onto main  │
└───────────────────────┘   └────────────────────────────────┘
```

**Branch list**
- A click on a branch, left or right, opens its box. → opens it from the keyboard. Return still switches at once.
- A remote branch is listed beside the local one of the same name when it has other commits, as after Fetch; it can be merged and rebased onto, not switched to. *(proposed)*
- A right click on the branch button opens Fetch and Push alone.
- A Git menu holds the same actions; Push… is ⇧⌘K, as in WebStorm. *(proposed)*

**Fetch** gets all remotes. It never touches files or branches of the user.

**Push** always asks first.
- It asks the remote first where the branch is now, and gets commits that are missing here. The question names the branch, the remote and the commits. A branch that is not on the remote yet is created there and tracked.
- It goes to the branch of the same name, also when the branch tracks another one: `git switch -c fix origin/main` must not push to `main`. *(proposed)*
- When the remote has commits that the branch lacks, as after a rebase, the question is another one: Force Push. It lists the commits that are in the remote branch only, without those whose very same change is in the local one.
- Force push is never offered for `main`, `master` and the remote's default branch, nor when there is nothing of one's own to push.

**Merge and Rebase**
- No stash. When uncommitted work is in the way, git refuses and its reason is shown.
- Asks first while Claude or a command works in the window.
- On a conflict the branch button says Merging or Rebasing, and the files are marked `!` in Changes. The user resolves them with Claude or in the terminal. The button then offers Continue and Abort.
- Continue marks a file as resolved when it was a conflict of two texts and has no markers left. Others, such as a file deleted on one side or one that is binary for git, need a decision that only `git add` or `git rm` can tell; Continue names them and does nothing. *(proposed)*
- Abort always asks: it throws away what was resolved.

**Feedback.** The button says what runs, then for three seconds what was done ("Pushed", "Up to date"). Fetch and Push can be stopped with a click on it. Problems are shown as a sheet. *(proposed)*

## Not included

Commit, stage, stash, making or deleting branches, tags, pull, choosing a remote, interactive rebase.

## Approaches

| Choice | Result |
|---|---|
| Run the actions in the terminal panel | Little code, but no questions, no state, and a prompt can wait unseen |
| libgit2 | A new library without the user's hooks, credentials and filters |
| **`/usr/bin/git` as for switching** | **Chosen.** Same hooks, same login, same errors as in the user's terminal |

## Safety

An independent review found the first version unsafe in several ways; each has a test now.

- **Ignored files.** Tried with git 2.54: a merge and a rebase replace an ignored file such as `.env` without a word, also with `--no-overwrite-ignore`. The app therefore looks first which files the action would write, and refuses when one that git does not track is in the way. Left open: a rebase that moves a new file into a folder the other branch renamed.
- **Force push** is `--force-with-lease=<branch>:<commit>` with the very commit whose loss the question described. If the remote moved since, git refuses.
- A push goes ahead only if the branch is still at the commit the question was about.
- Never `--autostash`, `--force`, `-X ours` or an editor: messages are git's own.
- One action at a time per window. Names go to git as full references, so none can be read as an option; a merge gets the shortest unambiguous name, because its message shows it.
- The app asks for no password: git uses the stored login, and without one it fails with a message.
