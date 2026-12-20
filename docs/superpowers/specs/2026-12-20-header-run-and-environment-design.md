# Header, Run Buttons, Environment Variables and Permissions Design

Status: **asked for** on 2026-12-20. Items marked *(proposed)* are details Claude chose while writing this down.

## Header

The buttons draw themselves and are flat, with a quiet background under the pointer and while their dropdown is open. The project has a badge with up to two letters, in a color that comes from its name *(proposed)*. The Node.js button has its icon and the version alone. Run and Restart are green, Stop is red. The symbols were black in dark mode because the toolbar colors what is inside a title by itself.

## Run

At the left of a script's output: Restart, or Run Again after it ended; Stop, and while it stops End It Now; the end of the output; Clear.

## Keys

⌘1 to ⌘6 show what the icons at the left show: files, changes, npm scripts, terminal, git log, pull requests. Code and chat moved to ⌘7 and ⌘8 *(proposed)*.

## Environment variables

⌘-click on the name in `process.env.NAME`, `process.env['NAME']`, `const { NAME } = process.env` or `import.meta.env.NAME` goes to its line in a `.env` or `.env.*` file, from the folder of the file up to the repository. Several are listed, the nearest first, without their values *(proposed)*, as these can be secrets. When no file sets it, nothing happens.

## Permissions

macOS remembers a permission by the app's signature. Signed ad hoc, every build is another app to it, so it asked again after each install, not at each launch. `make identity` makes a certificate on this Mac that every later build is signed with. Full Disk Access is for the user to give; the app menu explains it and opens the right page of System Settings. Everything that runs inside the app has that access too.

## Updates of Claude Code

The native installation updates itself in the background, and the new version counts from the next start. Every new chat is such a start. Whether the check also runs in the mode that the chat uses is not documented, so the account menu shows the installed version and runs `claude update` in a terminal when asked.
