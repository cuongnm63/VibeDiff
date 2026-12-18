# Ideas for later

Ideas the user asked to keep, not planned yet.

## Claude account per project (2026-12-18)
- Choose which Claude account a project's chat (and terminal) uses, and switch it per project.
- Likely mechanism: one Claude Code config folder per account; the app starts `claude` with `CLAUDE_CONFIG_DIR` set to that account's folder (the chat already reads CLAUDE_CONFIG_DIR in ClaudeLaunch.configDirectory). Login per account stays `claude auth login` run by the user in the terminal with the same variable.
- Open questions: where account folders live, how an account is named and listed, what happens to a running conversation when the account changes, whether the terminal pane follows the same choice.

## Settings in a local database (2026-12-18)
- Keep the app's settings (per-project account, layout, recent projects, chat preferences) in a local database instead of UserDefaults.
- Likely mechanism: SQLite through the system's libsqlite3 (no new library), one file under ~/Library/Application Support/VibeDiff.
- Open questions: what moves from UserDefaults, migration of existing settings, whether secrets are ever stored (they should not be: tokens stay in Claude Code's own config).
