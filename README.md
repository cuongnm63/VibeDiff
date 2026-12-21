# VibeDiff

VibeDiff is a small macOS app for people who let [Claude Code](https://www.claude.com/product/claude-code) write the code and want to review what it did. One window shows the changed files on the left, the changes in the middle, and on the right chats with Claude Code, with terminals below the code. The list and the open file follow along while Claude works. There is nothing to refresh. [See it on its website](https://cuongnm63.github.io/VibeDiff/).

It reads your project and changes it only through the git actions you choose: committing, and switching, merging, rebasing, fetching and pushing branches. You cannot edit in it: ask Claude, or use the terminal. Leaving those out is what keeps it light: without the chat it takes between 35 and 140 MB of memory; the chat's figures are below.

![Asking Claude for a fix: the diff appears while Claude works, and a card asks before the tests run](website/media/ask.gif)

![Going from change to change, then side by side and within the whole file](website/media/read.gif)

![Opening a pull request, reading its files and sending a comment](website/media/review.gif)

![A changed file as one column, next to the list of changes](docs/images/unified-dark.png)

![The same change side by side, in light mode](docs/images/split-light.png)

![A conversation in the chat pane, with a permission card, next to the change it made](docs/images/chat-dark.png)

![The same in light mode](docs/images/chat-light.png)

The chat is hidden in some of them (⌘J). All are renders of the app's real window, drawn off screen, with an invented conversation replayed by a stand-in for `claude` on an invented repository, and a stand-in for GitHub; they are not recordings of a session with Claude.

VibeDiff is an independent project. It is not made, checked or supported by Anthropic. Claude Code is a separate program that you install yourself.

## What it does

- Has three lists at the left, behind icons: **Files**, the whole project as a folder tree with the changed files marked; **Changes**; and **Scripts**.
- Lists modified, added, deleted and renamed files as a folder tree, and new files that git does not know yet. Files in `.gitignore` are left out. Names have WebStorm's colors: blue for changed, green for added, red for new files that were not added to git yet, gray for deleted.
- Opens a file of the tree with a double click; one click selects it, and with ⌘ or ⇧ several. Folders of editors, `.idea` and `.vscode`, are left out there.
- Keeps every file you click in Changes, or open, in a tab above the code. Walking through the files with the keyboard uses one passing tab, in italics; a double click keeps it. A tab stays when its file is committed, and remembers where you were in it.
- Opens a file by its name: ⇧⌘N, then a few letters of it, such as `crtst` for `cart.test.ts`, or `cart.ts:42` for a line.
- Shows a change in one column, side by side, or within the whole file. Unchanged parts are folded; click a fold to open it.
- Marks the exact words that differ within a changed line.
- Closes and opens functions and other blocks with the arrows next to the line numbers, in JavaScript, TypeScript, JSX, CSS, SCSS and JSON.
- Shows a Markdown file as a page, with headings, lists, tables and colored code. One with changes shows those first; the symbol at the right above the code switches between page and text.
- Goes to a definition with ⌘-click, in JavaScript and TypeScript: on a component, a function, a type or a variable, and on the path of an import. Hold ⌘ to see what is a link. It follows `index` files, names that are passed on, the aliases in `tsconfig.json` and the packages of a monorepo; ⌘-click on a definition lists its usages. On `process.env.API_URL` it goes to the line of the nearest `.env` file, also one that git ignores. ⌥⌘← goes back to where you were.
- Keeps the first lines of the functions and classes around the code in view while you scroll, with who wrote them; a click goes there.
- Says above every function, also one in an object such as `api.load`, class, type and exported constant how many places use it, in JavaScript and TypeScript; click "3 usages" to see them as colored code. The name of what nothing uses is gray, also that of a function in an object, unless the whole object is handed on. Between files it follows the imports. Methods are found by name alone, so their number has a `~`.
- Compares with the latest commit. Three symbols at the right end of the tabs choose between one column, two columns and the whole file.
- Finds text in the open file and in all files: ⇧⌘F lists the files and lines and shows the code around the chosen one, with case, whole words, regular expressions, a file mask and a folder to narrow it.
- Switches between the open files with ⌃⇥, the last one first.
- Shows the project and the current branch at the top of the window. Each is a dropdown: click it and type to filter. The pointer on a branch shows what can be done with it. Branches are in folders there, `feature/cart` as `cart` in `feature`, until you type. Another project opens in its own window. Another branch is switched to with `git switch`; when git refuses, because uncommitted work or a file it ignores would be lost, you see its reason and nothing changes.
- Merges a branch into the current one or rebases the current one onto it: click the branch in the list. After a conflict the files are red in Changes and the branch button offers Continue and Abort. Fetch and Push are above the list, in the button's context menu and in the Git menu.
- Commits with ⌘K: every changed file gets a box, a click on its name shows its changes, and the message goes below the list. Only the checked files are committed, as they are on disk; files that git does not know yet start unchecked. Commit and Push… then shows what would be pushed and asks.
- Asks before every push, with the commits it would send. After a rebase it offers a force push instead and names the commits that would be lost on the remote; never for `main`, `master` or the remote's default branch, and never over commits that the question did not know.
- Shows the git log with the branch icon at the bottom left: the branches in the same folders, from A to Z, and next to them the commits with the lines between them, and the files of a commit. Double-click a commit, or click one of its files, to see its files and changes in a window. The context menu of a commit checks it out or starts a branch there; that of a branch switches, merges or rebases.
- Has a caret in the code: the arrow keys move it, with ⌥ by words, with ⌘ to the ends of the line or the file, with ⇧ they select.
- Says who wrote the line with the caret: the author and the date stand behind its end. A click on them shows the commit.
- Shows the history of a file or of the selected lines in a window over the code, also under earlier names: right-click in the code, or on a file in the lists. Esc closes it.
- Reverts files to the latest commit: ⌘R shows the changes of the file and asks, ⇧⌘R lists all changed files with boxes, and a click on one shows its changes. What is selected in the list at the left comes first, else it is the open file. The versions that go away are put in the Trash. Return confirms these questions, as all others, except for a force push and for aborting a merge or rebase: nothing brings back what those lose.
- Lists under Changes what was added, modified, renamed or deleted. New files that git does not know yet are only counted there; a click on "3 unversioned" lists them. What `.idea` and `.vscode` hold is left out.
- Shows every file and folder with its icon from Atom Material Icons: React, TypeScript, SCSS, Markdown, `.env`, `package.json` and 2,000 more.
- Adds files to git, deletes them, shows them in Finder and copies their paths from the context menu of the lists. Deleted files go to the Trash.
- Shows the pull requests of the project that wait for your review on GitHub, GitLab or Bitbucket: the icon at the left, with their number on it, or ⌘3. Which of the three it is comes from the project's git remotes, also for a GitLab server of your own, and the icon shows it. Each opens as one page, with its state, checks, reviewers, description, files and what was said; a click on a file opens a window with all files in their folders at the left and the changes of the chosen one at the right. For your own, Add asks as many people as you like for a review. Below you write a comment, request changes or approve. An approval is for the commit you looked at: if someone pushed in the meantime, nothing is sent. What changes there shows up by itself, on GitHub and GitLab within seconds.
- Comments on the code of a pull request: point at a line of its diff and click the + at the left, or select several lines first. A line with comments has a speech bubble there, gray when they are resolved; a click shows them and takes an answer.
- Opens the windows again that were open when you quit, each where it was, with its tabs of files. The recent projects can be in groups: New Group makes one of projects in the list and of folders that are not in it yet, the right button changes it, and typing its name finds what is in it. After the last one is closed, the list of recent projects comes; closing that quits. ⌘Q asks first.
- Runs the scripts of every `package.json`, listed below the files or changes at the left, with npm, yarn, pnpm or bun, whichever the project uses, and its shell scripts (`.sh`, `.bash`, `.zsh`), which run in the top folder of the project with the shell that their first line names. Run in the context menu of such a file does the same. The button next to it chooses the Node.js they run with: what `.nvmrc` asks for, an installed version of nvm, fnm, Volta, asdf or mise, or that of your shell. Every branch keeps its own choice. A double click runs one; its output shows below the code, in a tab of its own. Run, Restart and Stop are at the top right, next to a dropdown of the scripts you used in this project: choose one to run it again. Next to the output are buttons for Restart, Stop, the end of the output and Clear. A number on the npm icon says how many are running.
- Talks to Claude Code in a chat on the right: answers stream in with formatting, tables and colored code, also for shell commands, YAML and diffs (point at code to copy it), and what Claude did in a row shows as one line ("Ran 3 commands, edited 2 files"). A click opens it to a line for each, and a click on one of those shows all of it: the command and its output, or the lines an edit changed. A file Claude changed is a link to its diff in the middle.
- Tells Claude which file you have open, with every message; the chip above the message shows it, and × leaves it out. Select code and click Send to Claude, or press ⌥⌘K, to ask about exactly that. Right-click files and choose Add to Claude to refer to several of them in one message. ⌘V in the input adds the pictures on the clipboard, a screenshot or image files copied in Finder, as many as you like; each shows above the message with × to leave it out.
- Asks every permission question as a card: Allow, Allow Always (the card says what that writes), or Deny with a reason. Questions from Claude show their choices as buttons, and a plan shows as text you approve or send back. VibeDiff never answers a question by itself.
- Sends while Claude works: the message waits as "Queued" until its turn. Stop interrupts the turn. Under the input you choose the permission mode (Ask, Accept Edits, Plan, Auto) and the model, and the next chat begins with them; `/` at the start of the input lists Claude Code's slash commands and skills, also by a later part of their name, and says which skills only another account has.
- Holds several chats at once, a tab each. Each has its own `claude`, so one can work while you write in another. A dot on the tab says that Claude works, waits for your answer or has a problem.
- Uses another Claude account for each project if you like: the button below the message field shows the email of the login, adds accounts, and chooses one for the project. Each account has a config folder of its own, such as `~/.claude-work`. Folders like that which your terminal already uses are found by themselves, `~/.claude` as Main, and a project begins with the one it has conversations in.
- Uses the Claude Code that is installed, so a new chat always has its latest version; a chat that is open keeps the one it began with. The account menu shows the version and can update it.
- Shows how much of your Claude plan is used: two small bars below the message field, for the 5-hour and the 7-day limit. A click shows the numbers and when the limits begin again.
- Continues the last conversation of the project (File › Continue Last Conversation), or any earlier one: `/resume` in the chat lists them, and typing filters. The earlier messages are shown.
- Opens terminals below the code, as many as you want, next to the scripts. Each is your own shell in the project folder. A click on a link opens it: an address in your browser, a file of the project, such as `src/cart.ts:42`, in a tab at that line.
- Follows the light or dark appearance of macOS. Uses the JetBrains Mono font if it is installed, otherwise the system's own.

## Requirements

- macOS 14.4 or later on a Mac with Apple silicon. It is made and tested on macOS 26 and later; on older versions some details may look different.
- Apple's Command Line Tools, for `git` and to build the app: `xcode-select --install`. Xcode is not needed.
- Claude Code, for the chat, installed and logged in as for the terminal. Without it the chat says that it was not found, and everything else works.
- For pull requests, what the project's service needs. Without it only their list is empty.
  - GitHub: the [GitHub CLI](https://cli.github.com), logged in with `gh auth login`.
  - GitLab: the [GitLab CLI](https://docs.gitlab.com/cli/), logged in with `glab auth login`, for your own server with `--hostname`.
  - Bitbucket Cloud: an API token, which VibeDiff asks for and keeps in your keychain. It needs the scopes `read:user:bitbucket`, `read:repository:bitbucket`, `read:pullrequest:bitbucket` and `write:pullrequest:bitbucket`.

## Build and install

A disk image is on the [releases page](https://github.com/cuongnm63/VibeDiff/releases); see the note about the signature below. Or build it:

```bash
git clone https://github.com/cuongnm63/VibeDiff.git
cd VibeDiff
make install
```

This builds the app and copies it to `/Applications`. An older VibeDiff there is replaced; if it is running, `make install` stops and asks you to quit it first. The first build also downloads the terminal library.

Other commands: `make run` builds and opens the app without installing it, `make dmg` makes a disk image in `build/`, `make test` runs the tests.

**About the signature.** The app has no Apple developer certificate and is not checked by Apple ("notarized"). A copy you build yourself opens normally on the same Mac. A copy you download, for example as a disk image, is blocked the first time. If you trust where it came from, try to open it once, then go to System Settings, Privacy & Security, and choose Open Anyway. Building it yourself avoids the question.

## How to use it

1. Open a git repository: choose one of the recent projects or Open Folder… when the app starts, press ⌘O, drop the folder on that window or on the app's icon, or run `open -a VibeDiff path/to/project`. Each project gets its own window, and each window its own chats.
2. Write to Claude in the chat on the right. Return sends, Shift-Return starts a new line. Answer the cards when Claude asks. Click a file in a tool line to see its diff.
3. Press ⌥↓ to go from change to change. After the last change of a file it goes on to the next file.

The chat starts `claude` from your login shell's environment, as your terminal would, in the repository's top folder. If Claude Code is not logged in, the chat says so, and Log In opens a terminal with `claude auth login`, which continues in your browser; then send your message again. Things the chat does not do, such as `/config`, are one click away in the terminal (its icon at the bottom left, or ⇧⌘J). To use a `claude` that is not on your shell's PATH, run `defaults write com.cuongnguyen.VibeDiff ClaudePath /path/to/claude`.

The first time a project is inside your Desktop, Documents or Downloads folder, macOS asks whether VibeDiff may read it.

The two controls in the middle of the top choose how a change is shown and what it is compared with.

### Shortcuts

| Keys | Action |
|---|---|
| ⌥↓ / ⌥↑ | next / previous change, continuing into the next file |
| ⌘] / ⌘[ | next / previous file |
| ⌘1 | show the open file in the file tree, with its folders opened |
| ⌘2 / ⌘3 | changes / pull requests |
| ⌥1 / ⌥2 / ⌥3 | show or hide the scripts / the git log / the terminal |
| ⌘7 / ⌘8 | go to the code / chat |
| ⌘T / ⇧⌘T | new chat / new terminal |
| ⌘+ | a new tab where the keyboard is: a chat, a terminal, or a file to choose |
| ⇧⌘] / ⇧⌘[ | next / previous tab where the keyboard is: files, chats, or terminals and scripts |
| ⌃⌘1 / ⌃⌘2 / ⌃⌘3 | Unified / Split / Full File |
| ⌘B / ⌘J / ⌥⌘J | show or hide the left pane / the chat / the panel below the code |
| ← / → | in the lists at the left: close / open a folder |
| ⌘R / ⇧⌘R | revert the file / choose files to revert; both show the changes first |
| ⌘⌫ | delete the selected files, or the open one from the code; asks first |
| ⌥⌘R / ⌥⇧⌘R / ⌃⌘R | run or restart the script / stop it / run one that was used before |
| ⇧⌘J | show or hide the terminal |
| Return / ⇧Return | in the chat: send / new line |
| ⌘-click | go to the definition of a name, or to the file of an import |
| ⌥⌘← / ⌥⌘→ | back to where you followed a link / forward again |
| ⌥⌘- / ⌥⌘= | close / open the block around the line you clicked |
| ⌥⇧⌘- / ⌥⇧⌘= | close all functions / open everything |
| ⌥⌘K | put the selected code in the chat |
| ⌘F | find in the open file |
| ⌘G / ⇧⌘G | next / previous match |
| ⇧⌘F | find in files; ⌥C, ⌥W and ⌥X there for case, words and regex |
| ⌃⇥ / ⌃⇧⇥ | switch between the open files: hold ⌃, let go to open, ⌫ closes one |
| ⇧⌘N | go to a file by its name |
| ⌘O | open a folder |
| ⌃⌘P / ⌃⌘B | switch project / branch: type to filter, ↑ ↓ and Return to choose, → to open a folder or for what can be done with a branch, Esc to clear and close |
| ⌘K | commit: choose files, write the message, ⌘↩ commits, Esc closes |
| ⇧⌘K | push the current branch: shows the commits and asks |
| ⇧⌘1 | the welcome window with the recent projects |
| ⌘W / ⌥⌘W | in the code: select the word, then the expression, the statement and the functions around it / take back the last step |
| ⇧⌘W | close the tab where the keyboard is; asks while Claude, a command or a script runs in it. ⌘-click on the cross of a tab closes the others |
| ⌘C / ⌘A | copy / select all |
| ⇧⌘C | copy the path of the open file, or of those selected in the list at the left |
| ⌘X / ⌘V | cut / paste; cut works in the two search fields |
| ⌘Z / ⇧⌘Z | undo / redo in the two search fields |
| ⌘M / ⌘H / ⌥⌘H / ⌘Q | minimize / hide / hide other apps / quit |

While a terminal or a script has the keyboard, ⌥↓ and ⌥↑ go to it, because shells and `claude` use them. A program that uses the mouse itself gets the clicks: hold ⌘ to open a link there, and ⌥ or ⇧ to select text. In the find bar and the search panel, Return goes to the next match or opens the result, and Esc closes them.

Find in Files ignores upper and lower case until you turn on Match Case. Find in the open file always ignores it.

## Measured figures

Version 1.0.0 on an 8-core Apple silicon Mac with a Retina display and macOS 27.3, in a window of 1920 x 961 points. "Large file" is a TypeScript file of 10,000 lines (505 KB) with 15% of its lines changed.

| What | Figure |
|---|---|
| Memory after starting, with nothing to show | 35 MB |
| Memory with the large file open | 95 MB, up to 140 MB for a moment while it changes |
| Memory over 30 minutes and 100 different files | 44 to 60 MB between two files, no growth |
| From saving a file to seeing the change | about 0.5 seconds, at most 0.8 |
| Our own drawing code, for the full code pane while scrolling the large file | at most 6 ms; single whole frames in split mode, with the work of macOS, reached 10.5 ms |
| Processor time when nothing happens | 0.01 seconds in two minutes |
| Memory with a repository of 100,000 files, version 1.1.0, Files shown, in a test program | 128 MB |
| Opening a folder in that repository | 2 to 3 ms |

These figures are for VibeDiff alone. `claude` is a separate program and needs its own memory. The drawing times were taken in a test program, the rest in the app itself. When its window is hidden, macOS slows the app down and changes can take about 2 seconds to arrive. All figures and how they were measured are in the [design document](docs/superpowers/specs/2026-12-17-vibediff-design.md#measured-results).

The chat, version 1.2.0, same Mac. "Long conversation" is 200 turns, each with a 2,000-character answer that contains a 40-line code block and five tool calls with 8 KB results, streamed in pieces of 40 characters.

| What | Figure | Target |
|---|---|---|
| Memory after streaming the long conversation, scrolling through it and opening 20 tool lines | 137 MB | at most 150 MB |
| Memory after loading it as earlier messages (13 MB transcript), scrolling and opening 20 tool lines | 145 MB | at most 150 MB |
| Memory of the app while it shows the 200 turns, no scrolling, version 1.1.0 | at most 97 MB | at most 150 MB |
| Streamed text drawn by the next frame after it arrives | 100% of 10,000 pieces | all |
| The same in milliseconds, 95% of the pieces | 22 ms; waiting for the next frame alone takes up to 16.7 ms | 16.7 ms, not met |
| Drawing per frame while text streams, 95% of frames, including turning our drawing into pixels | 10.4 ms | 8 ms, not met |
| Drawing per frame while scrolling the long conversation, 95% of frames | 3.3 ms | 8 ms |
| Longest pause of the window while it loads the earlier messages | 30 ms | 50 ms |
| Processor time in two quiet minutes after the long conversation, version 1.1.0 | 0.00 seconds | about 0 |
| `claude` processes left 3 seconds after closing a window during an answer | none | none |

These were measured with a stand-in for `claude` that replays an invented conversation, not with the real model, on a locked screen, mostly in a test program, which starts 16 MB above the app; the chat pictures above were made the same way. `claude` itself needs about 150 to 170 MB, for each chat you open. Drawing misses its target only while a long paragraph grows: each frame draws the whole paragraph again, and the long conversation's paragraphs have 1,800 characters. The details are in the [chat design](docs/superpowers/specs/2026-12-18-chat-pane-design.md#measured-results).

## Limits

- No editing, staging or code completion. A commit takes whole files, not single lines, and cannot amend the last one. A branch can only be started from a commit in the git log, and none can be deleted. There is no pull: fetch, then merge or rebase.
- One git repository per window. A folder that holds several repositories does not work as one project; open each repository on its own.
- Files over 2 MB and binary files show a short message instead of their content.
- Lines over 2,000 characters are cut on screen and have no colors.
- Syntax colors exist for JavaScript, JSX, TypeScript, TSX, CSS, SCSS and JSON, in files up to 512 KB, and simpler ones for shell scripts, YAML and every file with `.env` in its name. Everything else is plain text.
- ⌘-click does not go into installed packages; it says which one a name comes from. The type of a value is not known, so a method of one is looked for by name in all classes and objects, with a list when there are several. Removed lines and files from the git log have no links.
- Pull requests are those of the service where `origin` is, or else the first remote that VibeDiff knows; without any, those on GitHub. Only those of the repositories in the project's remotes are listed, so for a fork the original has to be a remote too; a project without remotes lists all of yours on GitHub. GitHub Enterprise and Bitbucket Data Center are not recognized. A GitLab server is recognized by "gitlab" in its name or by a login in `glab`.
- The services tell only servers when something changes, so VibeDiff asks: every 5 seconds for the one on screen, every 10 for the list, once a minute for the number on the icon while neither is shown or another app is in front. Bitbucket allows about 1,000 requests per hour, so there it is every 30 seconds, 60 and 5 minutes. GitHub's search, which makes the list, can itself be some seconds late. Comments on code go on lines that changed or are at most 3 lines from a change, which is what GitHub takes, and each is sent at once, not collected into a review. Threads cannot be resolved here, and nothing can be merged. The list holds at most 50 waiting ones, the page the latest 50 comments and 50 reviews, and people show with their initial instead of a picture.
- A project search shows the first 500 results. Scripts shows the first 500 packages with 500 scripts of each and the first 500 shell scripts, and only files that git knows or that are new. A submodule shows as a file in Files.
- Scripts run as they are, without arguments. Other task runners, such as `make`, belong in the terminal.
- Chats and terminals end with their window; when it opens again only its tabs of files come back. The chat sends text only: no images or attachments, and no editing of earlier messages. Continue Last Conversation shows about the newest 500,000 characters of earlier messages. A tool call's input and result are shown up to 16 KB each; the whole text stays in Claude Code's own transcript.
- A conversation stays with the Claude account it began with. Accounts share no settings, skills or plugins. Two Claude Console logins without an API key cannot be kept apart, because Claude Code stores these outside its config folder. Terminals follow the project's account unless your shell sets `CLAUDE_CONFIG_DIR` itself; scripts do not.
- The bars need a Claude subscription; with an API key there are none. They are read at most every 5 minutes while you chat, with a short run of `claude -p /usage`, so they can be a little behind.
- The chat depends on the `stream-json` interface of Claude Code, which is partly undocumented. It was built against Claude Code 2.1.352; a later version may change it. Unknown messages are skipped, and the terminal still works as before.
- macOS 14.4 or later and Apple silicon only.

## Privacy

VibeDiff has no account, no statistics, no update check, and no code that connects to the network. It reads your project through local `git` commands that do not change the repository; only the git actions you choose do, such as committing, switching the branch or pushing, with the repository's own hooks and filters, as in a terminal. It remembers the window layout, the list of recent folders, the names and folders of your Claude accounts, and for each project its account, the open folders and the scripts you ran, in `~/Library/Application Support/VibeDiff` on your Mac. Logins are not among them: Claude Code keeps those in the keychain. The chat itself writes nothing to your project; Allow Always can make Claude Code write `.claude/settings.local.json`, and the card says so first.

Some things in its window use the network, none of them by VibeDiff itself:

- **The chat.** It runs `claude`, which sends your prompts and parts of your code to its provider, as it does in a terminal. Claude Code also runs the project's own hooks from `.claude/settings.json`, even in a folder you never trusted, exactly as it does in a terminal.
- **Pull requests**, from the first time you open their list. VibeDiff runs `gh` or `glab`, which use their own login; VibeDiff never sees it. For Bitbucket it runs macOS's `curl` with the token you gave it, which it reads from your keychain; like the login of the other two, programs that you run can read it there. It asks the service of the project for your pull requests, on GitHub and GitLab also those of other projects, and for the files you open. It sends something only when you click Comment, Reply, Approve or Request Changes (or press ⌘↩ in the box for a line); the last two ask once more.
- **What runs in the terminal**, `claude` included, and the scripts you run.
- **Git, in three cases.** Fetch and Push talk to the repository's remotes, with the login that git has stored. Switching, merging and rebasing run the repository's own hooks and filters, and Git LFS downloads files then. In a partial clone (`git clone --filter=...`), git downloads a file version that is missing on your Mac when something asks for it. Showing a change can ask for it, and so can a search in the project or switching the branch.

A link in the chat, a pull request or the terminal opens in your browser only when you click it, and in the first two only for `http`, `https` and `mailto`. Images in Claude's answers and in pull requests show as their description; nothing is downloaded.

## Libraries

| Library | Use | License |
|---|---|---|
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) 1.99.6 | terminal | MIT, with parts from xterm.js, Ghostty and libsixel (MIT) and data tables from Unicode (Unicode License) |
| [tree-sitter](https://github.com/tree-sitter/tree-sitter) 0.27.3 | reading code for syntax colors | MIT, with parts from ICU (Unicode and ICU licenses) |
| Grammars for [JavaScript](https://github.com/tree-sitter/tree-sitter-javascript), [TypeScript](https://github.com/tree-sitter/tree-sitter-typescript), [JSON](https://github.com/tree-sitter/tree-sitter-json), [CSS](https://github.com/tree-sitter/tree-sitter-css) and [SCSS](https://github.com/tree-sitter-grammars/tree-sitter-scss) | the same | MIT |
| The icons of GitHub and of pull requests from [Octicons](https://github.com/primer/octicons) | the list of pull requests | MIT |
| The icons of GitLab and Bitbucket from [Simple Icons](https://simpleicons.org) | the same | CC0 |

The license texts are in [LICENSES](LICENSES) and inside the app, under `Contents/Resources`.

## License

VibeDiff is under the [MIT license](LICENSE).
