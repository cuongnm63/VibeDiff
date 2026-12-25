# Linear issues

Status: approved in chat on 2026-12-25.

## Why

Work begins with an issue and ends with a pull request. VibeDiff has the second half; for the first one had to go to Linear, copy the text for Claude and type the name of the branch.

## What it does

- A fourth icon at the left, "Issues" (⌘4), opens a screen of its own as the pull requests do: at the left the open issues assigned to the user, in groups by their state, beside them the chosen one.
- An issue shows its title, description, comments, state, priority, labels, project and links.
- **Create Branch** asks for a branch with the name that Linear suggests, from the present commit.
- **Send to Claude** goes to the project and puts the number, title, address and description in the input of its chat. The user looks at it and sends it.
- The state can be changed and a comment written. Both are sent by a click on them only; the app changes nothing in Linear on its own.
- When the name of the branch contains the number of an issue, a button beside the branch shows it, and a click opens it. A pull request shows the issue of its branch in the same way.

Not in it: making issues, cycles, pictures in a description (there is a link), more than one workspace.

## How

| Way | For | Against |
|---|---|---|
| **An API key in the keychain, asked through `/usr/bin/curl`** (chosen) | As Bitbucket: no new library, no network code in the app, nothing to install | The user makes a key once |
| OAuth | No key to copy | Needs a registered app and a server or an open port for the answer |
| Through Claude Code's connector for Linear | No key | Uses the user's tokens for each look at a list, and is slow |

- `LinearClient` (core) sends GraphQL to `https://api.linear.app/graphql`. The key goes to curl on the standard input, as a line of its settings; the query goes through a file. Redirects are not followed, so the key reaches no other host.
- `LinearMonitor` (app) is one for all windows. It asks only while its screen can be seen: every 60 seconds for the list, 30 for the open issue, and more rarely behind another app. Linear allows 2,500 requests per hour for a user and asks not to poll often. Once for each branch whose name has the number of one of its teams.
- Nothing is asked before a key was saved.
- The issue screen has no chat of its own: work on an issue happens in the project.
- Everything from Linear was written by someone: it is only shown, links open for `http`, `https` and `mailto`, and control characters are taken out before the text reaches Claude's input.
- Tests use a stand-in for `curl` and a keychain file of their own.
