# Claude accounts per project, and settings in a database

## Why

One person can have a Claude account for work and another of their own. Which one is right depends on the project, so the project remembers it.

## Accounts

Claude Code's documentation describes one way to keep several logins on a Mac: a config folder for each, chosen with `CLAUDE_CONFIG_DIR`. The login is in the keychain, a separate entry for each folder. VibeDiff does exactly this:

- An account is a name and a folder, `~/.claude-work` for "Work". The app makes no folder and reads no login; Claude Code does both.
- "Default" is no account: `claude` starts as the login shell has it.
- With an account, `CLAUDE_CONFIG_DIR` is set, and variables that log in another way or elsewhere are left out (`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN` and others): Claude Code would prefer them, and the account would silently not be used.

## In the window

- The button below the message field names the account of the chat, with the email that Claude Code gives when it starts. Its menu chooses another one for the project, adds, renames and removes accounts, and logs in. Below each name is what `claude auth status` says.
- A conversation stays with the account it began with: Claude Code keeps it in that account's folder and cannot resume it from another one. After a change, chats that have no conversation are started again with the new account, and what was typed in them stays; if the shown chat has a conversation, a new tab opens.
- New terminals get the account's folder too, so `claude` typed there is the same account. Scripts do not.
- Log In opens a terminal and types `claude auth login` for that account. The rest happens in the browser.
- Removing an account takes it off the list. Its folder stays.

## Plan usage

Two bars at the right below the field show the 5-hour and the 7-day limit; a click opens all limits with their percentage and the time they begin again. Orange and red come from the severity that the server gives.

The numbers are in the `usage_report` of the message that answers `/usage`, which the Agent SDK's documentation describes as experimental. Sent in the conversation, it would show up there, so a separate `claude -p /usage` asks. That takes a second of CPU and the server limits how often it may be asked: once when a chat has started, then after a turn when the last answer is 5 minutes old, or on a click when it is 30 seconds old. Windows share the answers. Without a plan, or without an answer, there are no bars.

Looked at and not used: `rate_limit_event` in the stream (its units are not documented), the `get_usage` control request (marked as internal), and the usage address on the network (it would need the login, which the app never reads).

## Settings

All settings move from the user defaults to one SQLite file, `~/Library/Application Support/VibeDiff/VibeDiff.db`, through the system's own library.

- One table of keys and values behind the same `KeyValueStorage` as before. Tables for each kind of setting would need a migration for each change and have no use yet: nothing is ever searched.
- The first start copies what the user defaults hold. They are not deleted, so an earlier version still works.
- All values are also in memory, and writes do not wait for the disk (`synchronous = NORMAL` with a write-ahead log): dragging a window writes its frame many times a second.
- A damaged file is moved aside and a new one begun. If no file can be made, the user defaults are used.
- `ClaudePath` stays in the user defaults, where it can be set from a terminal or as an argument.

## Not done

- Continuing a conversation with another account.
- Sharing settings, skills or plugins between accounts.
- Two Claude Console logins without an API key: Claude Code keeps these outside the config folder, so they cannot be told apart.
