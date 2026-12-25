# VibeDiff

VibeDiff is a small macOS app for people who let [Claude Code](https://www.claude.com/product/claude-code) write the code and want to review what it did. One window shows the changed files on the left, the changes in the middle, and on the right Claude Code itself, in its own terminal window, with more terminals below the code. The list and the open file follow along while Claude works. There is nothing to refresh. [See it on its website](https://cuongnm63.github.io/VibeDiff/).

It changes your project only through what you type in the code and the git actions you choose: such as committing, pulling and pushing, and what is done with branches, commits and stashes. For small corrections you can type in the open file; it has no code completion, language servers or plugins. Leaving those out is what keeps it light: it takes between 35 and 140 MB of memory, and each `claude` its own.

<picture><source media="(prefers-color-scheme: dark)" srcset="website/media/window-dark.webp"><img src="website/media/window-light.webp" alt="The changed files at the left, a file with its changes marked in the middle, Claude Code at the right"></picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="website/media/read-dark.webp"><img src="website/media/read-light.webp" alt="A click on the mark beside a change shows what was there before"></picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="website/media/review-dark.webp"><img src="website/media/review-light.webp" alt="A pull request with its description, reviewers, checks and files"></picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="website/media/issues-dark.webp"><img src="website/media/issues-light.webp" alt="The issues of Linear with their sub-issues, one of them open, and the chat with its number and title in Claude Code's input"></picture>

These are pictures of the app's real window, on an invented repository, with stand-ins for Claude Code, GitHub and Linear.

VibeDiff is an independent project. It is not made, checked or supported by Anthropic. Claude Code is a separate program that you install yourself.

## What it does

- Has three lists at the left, behind icons: **Files**, the whole project as a folder tree with the changed files marked; **Changes**; and **Scripts**.
- Lists modified, added, deleted and renamed files as a folder tree, and new files that git does not know yet. Files in `.gitignore` are left out. Names have WebStorm's colors: blue for changed, green for added, red for new files that were not added to git yet, gray for deleted.
- Shows the project's own folder at the top of the tree, with everything else inside it. ⌘C and ⌘V copy files and folders there, also from and to Finder, and ⌘X and ⌘V move them: into the selected folder or beside the selected file, never over something with the same name. Tabs follow a moved file, and git sees its new place.
- Opens a file of the tree with a double click; one click selects it, and with ⌘ or ⇧ several. Folders of editors, `.idea` and `.vscode`, are left out there.
- Keeps every file you click in Changes, or open, in a tab above the code. Walking through the files with the keyboard uses one passing tab, in italics; a double click keeps it. A tab stays when its file is committed, and remembers where you were in it.
- Opens a file by its name: ⇧⌘N, then a few letters of it, such as `crtst` for `cart.test.ts`, or `cart.ts:42` for a line. Folders are found too: Return opens one in Files.
- Shows a file as a whole with marks beside what changed: green for new lines, blue for changed ones, a red wedge where lines were removed, and the same at the right edge for the whole length. Click a mark beside a line to see what was there, and to go to the next one, or check **Show changes** above the file to have all of them open below their lines; click one at the right edge to scroll to that change. Two symbols at the right end of the tabs show all changes in one column or side by side instead, with unchanged parts folded; a second click goes back to the file.
- Marks the exact words that differ within a changed line.
- Lets you type in the open file, as a whole or in its changes: the colors, the marks and the tab follow with every letter, and the file is saved by itself half a second after the last one. Return keeps the indentation, Tab and ⇧Tab move lines, and ⌘Z takes back what you typed. When Claude changes the same file while you type, VibeDiff asks which version to keep.
- Closes and opens functions and other blocks with the arrows next to the line numbers, in JavaScript, TypeScript, JSX, CSS, SCSS and JSON.
- Shows a Markdown file as a page, with headings, lists, tables and colored code. One with changes shows those first; the symbol at the right above the code switches between page and text.
- Goes to a definition with ⌘-click, in JavaScript and TypeScript: on a component, a function, a type or a variable, and on the path of an import. Hold ⌘ to see what is a link. It follows `index` files, names that are passed on, the aliases in `tsconfig.json` and the packages of a monorepo; ⌘-click on a definition lists its usages. On `process.env.API_URL` it goes to the line of the nearest `.env` file, also one that git ignores. ⌥⌘← goes back to where you were.
- Keeps the first lines of the functions and classes around the code in view while you scroll, with who wrote them; a click goes there.
- Says above every function, also one in an object such as `api.load`, class, type and exported constant how many places use it, in JavaScript and TypeScript; click "3 usages" to see them as colored code. The name of what nothing uses is gray, also that of a function in an object, unless the whole object is handed on. Between files it follows the imports. Methods are found by name alone, so their number has a `~`.
- Compares with the latest commit.
- Finds text in the open file and in all files: ⇧⌘F lists the files and lines and shows the code around the chosen one, with case, whole words, regular expressions, a file mask and a folder to narrow it.
- Switches with ⌃⇥ between the tabs where the keyboard is: the open files, the last one first, the chats, or the terminals and scripts; in the list at the left, between Files and Changes.
- Shows the project and the current branch at the top of the window. Each is a dropdown: click it and type to filter. The pointer on a branch shows what can be done with it. Branches are in folders there, `feature/cart` as `cart` in `feature`, until you type. Another project opens in its own window. Another branch is switched to with `git switch`; when git refuses, because uncommitted work or a file it ignores would be lost, you see its reason and nothing changes.
- Merges a branch into the current one or rebases the current one onto it: click the branch in the list. After a conflict the files are red in Changes and the branch button offers Continue and Abort. Commit, Pull, Push, Fetch and the rest are above the list, in the button's context menu and in the Git menu.
- Looks for new commits when you come into a project: an arrow beside the branch says that there is something to pull, and the list of branches shows how many commits each one lacks, as `↓ 5`.
- Pulls with ⇧⌘P: you choose the remote, the branch and options such as `--rebase`. The usual ones are chosen already, so Return is enough. When both sides have new commits and no option is chosen, it asks whether to merge or to rebase.
- Knows submodules. Files shows what is in them, and the list of branches shows them at the top, with the number of new commits, and their branches below them. ⇧⌘P can pull one by itself; one that is on no branch moves forward to the branch that `.gitmodules` names, or the default one. A pull or a switch brings them to the commit that the project names; one that is on a branch is being worked in, so it stays there, and a pull gets what is new on that branch. Switch with Submodules also switches each of them to its branch of the same name. Submodules… lists them with their branches, where each can be switched, pulled and pushed by itself or opened in a window of its own. A push is refused while a submodule has commits that are only on your Mac.
- Starts, renames, compares and deletes branches, on the remote too. It names the commits that would be lost, and never deletes the main branch of a remote.
- Puts changes aside with Stash Changes…, also new files if you like, and lists the stashes to look into, apply or delete.
- Changes commits: Amend in the commit box, Undo Last Commit, and in the context menu of the git log Cherry-Pick, Revert Commit, Reset Branch to Here, Edit Message, Squash into Previous and Drop Commit, and tags. It says when a commit was pushed already. A reset never discards what is not committed.
- Takes your version or theirs of a file in conflict, from its context menu; what was in the file goes to the Trash.
- Commits with ⌘K: every changed file gets a box, a click on its name shows its changes, and the message goes below the list. Only the checked files are committed, as they are on disk; files that git does not know yet start unchecked. Commit and Push… then shows what would be pushed and asks.
- Asks before every push, with the commits it would send. After a rebase it offers a force push instead and names the commits that would be lost on the remote; never for `main`, `master` or the remote's default branch, and never over commits that the question did not know.
- Shows the git log with the branch icon at the bottom left, of all branches or of the one chosen above it: the commits with the lines between them, and the files of a commit. Double-click a commit, or click one of its files, to see its files and changes in a window. The context menu of a commit checks it out or starts a branch there; that of a branch, in the list of the branch button, switches, merges, rebases, renames or deletes it.
- Has a caret in the code: the arrow keys move it, with ⌥ by words, with ⌘ to the ends of the line or the file, with ⇧ they select.
- Says who wrote the line with the caret: the author and the date stand behind its end. A click on them shows the commit.
- Shows the history of a file or of the selected lines in a window over the code, also under earlier names: right-click in the code, or on a file in the lists. Esc closes it.
- Reverts files to the latest commit: ⌘R shows the changes of the file and asks, ⇧⌘R lists all changed files with boxes, and a click on one shows its changes. What is selected in the list at the left comes first, else it is the open file. The versions that go away are put in the Trash. Return confirms these questions, as all others, except for a force push and for aborting a merge or rebase: nothing brings back what those lose.
- Lists under Changes what was added, modified, renamed or deleted. The icons at the right show the files in their folders or as one list. New files that git does not know yet, and what `.idea` and `.vscode` hold, are left out.
- Shows every file and folder with its icon from Atom Material Icons: React, TypeScript, SCSS, Markdown, `.env`, `package.json` and 2,000 more.
- Adds files to git, deletes them, shows them in Finder and copies their paths from the context menu of the lists. Deleted files go to the Trash.
- Shows the pull requests of the project that wait for your review on GitHub, GitLab or Bitbucket: the icon at the left, with their number on it, or ⌘3. Which of the three it is comes from the project's git remotes, also for a GitLab server of your own, and the icon shows it. They have a screen of their own, the list beside the one you chose; ⌘1 and ⌘2 go back to the project. Each has two pages: Overview, with its description, its state, reviewers, checks and files at the side, what was said, and a box for your answer below; and Diff, with a list of its files, which a field filters, beside the changes of the chosen one. A thread shows the lines it is about: reply to it, resolve it, or both at once, and open it again. Send to Claude puts the pull request, or one thread, in the input of the chat that is open, for you to say what to do. The chat stays beside the pull requests and the issues, also when it is hidden in the project. For your own, Add asks as many people as you like for a review, and on GitHub also the teams of the repository, such as `dev-front-end`. Below you write a comment, request changes or approve. The button at the top right merges it the way the repository does: Merge, Squash and Merge or Rebase and Merge, with what else the repository allows behind its arrow. It is there if you may merge, and Status says what is still missing. It asks once more, and merges only the commit you looked at. An approval is for the commit you looked at: if someone pushed in the meantime, nothing is sent. What changes there shows up by itself, on GitHub and GitLab within seconds.
- Comments on the code of a pull request: point at a line of its diff and click the + at the left, or select several lines first. A line with comments has a speech bubble there, gray when they are resolved; a click shows them and takes an answer.
- Opens the windows again that were open when you quit, each where it was, with its tabs of files. The recent projects can be in groups: New Group makes one of projects in the list and of folders that are not in it yet, the right button changes it, and typing its name finds what is in it. After the last one is closed, the list of recent projects comes; closing that quits. ⌘Q asks first.
- Runs the scripts of every `package.json`, listed below the files or changes at the left, with npm, yarn, pnpm or bun, whichever the project uses, and its shell scripts (`.sh`, `.bash`, `.zsh`), which run in the top folder of the project with the shell that their first line names. Run in the context menu of such a file does the same. The button next to it chooses the Node.js they run with: what `.nvmrc` asks for, an installed version of nvm, fnm, Volta, asdf or mise, or that of your shell. Every branch keeps its own choice. A double click runs one; its output shows below the code, in a tab of its own. Run, Restart and Stop are at the top right, next to a dropdown of the scripts you used in this project: choose one to run it again. Next to the output are buttons for Restart, Stop, the end of the output and Clear. A number on the npm icon says how many are running.
- Asks to install the packages after you switch to a branch where a `package.json` or its lock file differs, wherever you switched: in VibeDiff, in a terminal or through Claude. Install runs `npm install`, or that of yarn, pnpm or bun, with its output in a tab below the code, which goes away when all went well and stays when not. It asks only for folders that have a `node_modules`. Run › Ask to Install Packages After Switching Branches turns it off.
- Runs Claude Code on the right, in its own terminal window, as you know it from the terminal: its permission questions, slash commands, `/resume`, modes (Shift-Tab) and models, and pictures pasted with Control-V. Each tab is one `claude` in the repository's top folder, named as Claude Code names the conversation. A file in its output, such as `src/cart.ts:42`, opens in the app at that line. VibeDiff never answers a question for it.
- Lets you change every shortcut, in VibeDiff › Keyboard Shortcuts… (⌘,) or right in the tutorial: click the keys and press others. The tutorial opens with your first project: it lights up one place of the window after another and says what it is for. The ? at the top right shows it again.
- In the projects where you turn it on, lists the open issues in Linear that are assigned to you, with ⌘4 or the icon below the pull requests. Each shows its description, state, priority, labels and comments. Create Branch starts the branch that Linear suggests for it, Send to Claude puts it in the chat's input, and you can change its state and comment. When the current branch has the number of an issue in its name, such as `mai/tea-12-round-the-total`, the header shows it, and a pull request from such a branch shows its issue; a click opens it.
  Turn it on in Project Settings, the gear at the top right. There you also choose which projects of Linear they come from, and what Send to Claude begins with: a skill or command of yours, which then gets the number and the title. If Claude Code knows a skill `linear-task`, that is the one. What is to be done comes first, then what is in progress and what is ready. Sub-issues stand below their issue, also on its page, with who has them.
- Select code and click Send to Claude, or press ⌘S: `@src/cart.ts#L12-18` goes into Claude Code's input, for you to ask about it. Code of a commit or a pull request goes in as text. Without a selection ⌘S names the open file, or right-click files and choose Add to Claude, to name them with `@`.
- Holds several chats at once, a tab each, each with its own `claude`, so one can work while you write in another. When Claude Code ends, Start Again continues its conversation.
- Uses another Claude account for each project if you like: the button beside the tabs of the chats lists them with the email of each login, chooses one for the project, and adds, renames and removes them. Each account has a config folder of its own, such as `~/.claude-work`. Folders like that which your terminal already uses are found by themselves, `~/.claude` as Main, and a project begins with the one it has conversations in.
- Uses the Claude Code that is installed, so a new chat always has its latest version; a chat that is open keeps the one it began with.
- Continues the last conversation of the project (File › Continue Last Conversation, which starts `claude --continue`), or any earlier one with Claude Code's `/resume`.
- Opens terminals below the code, as many as you want, next to the scripts. Each is your own shell in the project folder. A click on a link opens it: an address in your browser, a file of the project, such as `src/cart.ts:42`, in a tab at that line.
- Follows the light or dark appearance of macOS. Uses the JetBrains Mono font if it is installed, otherwise the system's own.

## Requirements

- macOS 14.4 or later on a Mac with Apple silicon. It is made and tested on macOS 26 and later; on older versions some details may look different.
- Apple's Command Line Tools, for `git` and to build the app: `xcode-select --install`. Xcode is not needed.
- Claude Code, for the chat, installed and logged in as for the terminal. Without it the chat says that it was not found, and everything else works.
- For issues, a personal API key of Linear, which VibeDiff asks for and keeps in your keychain. A key can be limited: it needs Read, "Create and update issues" and "Create comments".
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
2. Write to Claude in the chat on the right, as in a terminal. The changed files show up at the left while it works.
3. Press ⌥↓ to go from change to change. After the last change of a file it goes on to the next file.

The chat starts `claude` with your login shell's environment, as your terminal would, in the repository's top folder, and with the config folder of the project's Claude account. Logging in, `/config` and everything else work as in a terminal. To use a `claude` that is not on your shell's PATH, run `defaults write com.cuongnguyen.VibeDiff ClaudePath /path/to/claude`.

The first time a project is inside your Desktop, Documents or Downloads folder, macOS asks whether VibeDiff may read it.

The two controls in the middle of the top choose how a change is shown and what it is compared with.

### Shortcuts

| Keys | Action |
|---|---|
| ⌥↓ / ⌥↑ | next / previous change, continuing into the next file |
| ⌘] / ⌘[ | next / previous file |
| ⌘1 | show the open file in the file tree, with its folders opened |
| ⌘2 / ⌘3 / ⌘4 | changes / pull requests / issues |
| ⌥1 / ⌥2 / ⌥3 | show or hide the scripts / the git log / the terminal |
| ⌘7 / ⌘8 | go to the code / chat |
| ⌘T / ⇧⌘T | new chat / new terminal |
| ⌘+ | a new tab where the keyboard is: a chat, a terminal, or a file to choose |
| ⇧⌘] / ⇧⌘[ | next / previous tab where the keyboard is: files, chats, or terminals and scripts |
| ⌃⌘1 / ⌃⌘2 / ⌃⌘3 | Unified / Split / Full File |
| ⌘B / ⌘J / ⌥⌘J | show or hide the left pane / the chat / the panel below the code |
| ← / → | in the lists at the left: close / open a folder |
| ⌘R / ⇧⌘R | revert the file / choose files to revert; both show the changes first |
| ⌘X, ⌘C, ⌘V | in the file tree: cut or copy the selected files and folders, and paste them into the selected folder |
| ⌘⌫ | in the lists at the left: delete the selected files; asks first. In the code: delete the line |
| ⇥ / ⇧⇥ | in the code: move the selected lines right / left |
| ⌥⌘R / ⌥⇧⌘R / ⌃⌘R | run or restart the script / stop it / run one that was used before |
| ⇧⌘J | show or hide the terminal |
| ⌘-click | go to the definition of a name, or to the file of an import |
| ⌥⌘← / ⌥⌘→ | back to where you followed a link / forward again |
| ⌥⌘- / ⌥⌘= | close / open the block around the line you clicked |
| ⌥⇧⌘- / ⌥⇧⌘= | close all functions / open everything |
| ⌥⌘K | put the selected code in the chat |
| ⌘S | put the selected code in the chat; without a selection, name the open file there, or those selected in the list |
| ⌘F | find in the open file |
| ⌘G / ⇧⌘G | next / previous match |
| ⇧⌘F | find in files; ⌥C, ⌥W and ⌥X there for case, words and regex |
| ⌃⇥ / ⌃⇧⇥ | next / previous chat or terminal where the keyboard is in one; else switch between the open files: hold ⌃, let go to open, ⌫ closes one |
| ⇧⌘N | go to a file or folder by its name |
| ⌘O | open a folder |
| F1 / F2, or ⌃⌘P / ⌃⌘B | switch project / branch: type to filter, ↑ ↓ and Return to choose, → to open a folder or for what can be done with a branch, Esc to clear and close |
| ⌘K | commit: choose files, write the message, ⌘↩ commits, Esc closes |
| ⇧⌘P | pull, with the submodules: choose the remote, the branch and options, Return pulls |
| ⌥⌘N | new branch |
| ⌘, | change the keyboard shortcuts |
| ⇧⌘K | push the current branch: shows the commits and asks |
| ⇧⌘1 | the welcome window with the recent projects |
| ⌘W / ⌥⌘W | in the code: select the word, then the expression, the statement and the functions around it / take back the last step |
| ⇧⌘W | close the tab where the keyboard is; asks while a command or a script runs in it, while closing a chat ends its `claude` without asking. ⌥-click on the cross of a tab closes the others |
| ⌘C / ⌘A | copy / select all |
| ⇧⌘C | copy the path of the open file, or of those selected in the list at the left |
| ⌘X / ⌘V | cut / paste; in the code without a selection, ⌘X cuts the line, and ⌘V puts it above another |
| ⌘D | in the code: duplicate the line, or what is selected |
| ⌘/ | in the code: make a comment of the line, or of all selected lines, and back |
| ⌘Z / ⇧⌘Z | undo / redo what you typed; in the code until someone else changes the file |
| ⌘M / ⌘H / ⌥⌘H / ⌘Q | minimize / hide / hide other apps / quit |

While a terminal or a script has the keyboard, ⌥↓ and ⌥↑ go to it, because shells and `claude` use them. A program that uses the mouse itself gets the clicks: hold ⌘ to open a link there, and ⌥ or ⇧ to select text. In the find bar and the search panel, Return goes to the next match or opens the result, and Esc closes them.

Find in Files shows the lines it found with the colors they have in their files. It ignores upper and lower case until you turn on Match Case. Find in the open file always ignores it.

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

## Limits

- No staging and no code completion. Only files in UTF-8 can be typed in, not those of a commit or a pull request, and nothing closes brackets for you. A commit takes whole files, not single lines. There are no patches, no shelves, no worktrees, and no way to add a remote or clone a repository. A merge can be neither cherry-picked nor reverted, and commits before a merge cannot be edited.
- One git repository per window. A folder that holds several repositories does not work as one project; open each repository on its own.
- Files over 2 MB and binary files show a short message instead of their content.
- Lines over 2,000 characters are cut on screen and have no colors.
- Syntax colors exist for JavaScript, JSX, TypeScript, TSX, CSS, SCSS and JSON, in files up to 512 KB, and simpler ones for shell scripts, YAML and every file with `.env` in its name. Everything else is plain text.
- ⌘-click does not go into installed packages; it says which one a name comes from. The type of a value is not known, so a method of one is looked for by name in all classes and objects, with a list when there are several. Removed lines and files from the git log have no links.
- Pull requests are those of the service where `origin` is, or else the first remote that VibeDiff knows; without any, those on GitHub. Only those of the repositories in the project's remotes are listed, so for a fork the original has to be a remote too; a project without remotes lists all of yours on GitHub. GitHub Enterprise and Bitbucket Data Center are not recognized. A GitLab server is recognized by "gitlab" in its name or by a login in `glab`.
- The services tell only servers when something changes, so VibeDiff asks: every 5 seconds for the one on screen, every 10 for the list, once a minute for the number on the icon while neither is shown or another app is in front. Bitbucket allows about 1,000 requests per hour, so there it is every 30 seconds, 60 and 5 minutes. GitHub's search, which makes the list, can itself be some seconds late. Comments on code go on lines that changed or are at most 3 lines from a change, which is what GitHub takes, and each is sent at once, not collected into a review. Nothing is put into a merge queue or merged past the rules of the repository. The list holds at most 50 waiting ones, the page the latest 50 comments and 50 reviews, and people show with their initial instead of a picture.
- Issues are those of one Linear workspace, the one the API key belongs to, the 100 that changed last, with 100 comments each. VibeDiff asks every minute for the list and every 30 seconds for the open issue, only while they can be seen and the app is in front. It cannot create issues or assign them, and pictures in them are links.
- A project search shows the first 500 results. Scripts shows the first 500 packages with 500 scripts of each and the first 500 shell scripts, and only files that git knows or that are new. Project search, blame and the list of changes do not look into submodules: open one in its own window for that.
- VibeDiff asks to install packages 2 seconds after a switch, not after a pull, and not for a switch made while the project was closed.
- Scripts run as they are, without arguments. Other task runners, such as `make`, belong in the terminal.
- Chats and terminals end with their window; when it opens again only its tabs of files come back. Claude Code keeps the conversations, so Continue Last Conversation or `/resume` brings them back. A tab does not show whether Claude is working or waiting for you.
- A running chat stays with the Claude account it began with. Accounts share no settings, skills or plugins. Two Claude Console logins without an API key cannot be kept apart, because Claude Code stores these outside its config folder. Terminals follow the project's account unless your shell sets `CLAUDE_CONFIG_DIR` itself; scripts do not.
- macOS 14.4 or later and Apple silicon only.

## Privacy

VibeDiff has no account, no statistics, no update check, and no code that connects to the network. It reads your project through local `git` commands that do not change the repository; only the git actions you choose do, such as committing, switching the branch or pushing, and a fetch when you come into the project, which leaves your branches and files alone, with the repository's own hooks and filters, as in a terminal. It remembers the window layout, the list of recent folders, the names and folders of your Claude accounts, and for each project its account, the open folders and the scripts you ran, in `~/Library/Application Support/VibeDiff` on your Mac. Logins are not among them: Claude Code keeps those in the keychain. What Claude Code writes, such as `.claude/settings.local.json`, it writes as it does in a terminal.

Some things in its window use the network, none of them by VibeDiff itself:

- **The chat.** It runs `claude`, which sends your prompts and parts of your code to its provider, as it does in a terminal. Claude Code also runs the project's own hooks from `.claude/settings.json`, even in a folder you never trusted, exactly as it does in a terminal.
- **Pull requests**, from the first time you open their list. VibeDiff runs `gh` or `glab`, which use their own login; VibeDiff never sees it. For Bitbucket it runs macOS's `curl` with the token you gave it, which it reads from your keychain; like the login of the other two, programs that you run can read it there. It asks the service of the project for your pull requests, on GitHub and GitLab also those of other projects, and for the files you open. It sends something only when you click Comment, Reply, Approve, Request Changes or Merge (or press ⌘↩ in the box for a line), or ask someone for a review; Approve, Request Changes and Merge ask once more.
- **Issues**, once you connected Linear, and only in projects where they are turned on. VibeDiff runs macOS's `curl` with your API key, which it reads from your keychain, as for Bitbucket. It asks for your issues while you look at them, and once for the issue that the name of the current branch, or of a pull request's branch, has the number of. It changes something only when you choose another state or send a comment. Disconnect Linear, in the menu above the list, takes the key out of the keychain.
- **What runs in the terminal**, `claude` included, and the scripts you run.
- **Installing packages**, when you click Install after switching to a branch with other ones. As when you type it, the package manager downloads them and runs their install scripts and those of the project.
- **Git, in four cases.** When you come into a project or back to its window, at most every five minutes for the same branch, it runs `git fetch` for the remote of the current branch. If that needs a login that git has not stored, it fails without asking. Fetch, Pull and Push, updating submodules, and deleting a branch or pushing a tag there talk to the repository's remotes, with the login that git has stored. Switching, merging and rebasing run the repository's own hooks and filters, and Git LFS downloads files then. In a partial clone (`git clone --filter=...`), git downloads a file version that is missing on your Mac when something asks for it. Showing a change can ask for it, and so can a search in the project or switching the branch.

A link in a pull request, an issue, the chat or a terminal opens in your browser only when you click it, and in a pull request or an issue only for `http`, `https` and `mailto`. Images in pull requests show as their description; nothing is downloaded.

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
