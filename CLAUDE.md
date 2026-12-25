# VibeDiff

A macOS app that shows the changes Claude Code makes in a git repository: files, changes and scripts on the left, the diff in the middle, which can be typed in, with terminals and scripts below it, and on the right Claude Code in its own terminal window, a tab per chat. It exists to use little RAM. The designs and their reasons are in `docs/superpowers/specs/`; the chat specs there describe the chat VibeDiff drew itself until 1.2, which was replaced by Claude Code's terminal window.

## Commands

| Command | What it does |
|---|---|
| `make build` | debug build |
| `make test FILTER=GitClientTests` | one suite, or one test by name |
| `make test` | all tests |
| `make app`, `make run` | release app in `.build/app/`, and open it |
| `make install`, `make dmg` | copy to /Applications, and make a disk image |
| `make identity` | once on each Mac: a certificate of its own for signing, so macOS keeps the permissions after a new build |
| `make icon` | draw `Resources/AppIcon.icns` again after a change to `Resources/make-icon.swift` |

Run `make test` before every commit. `Tests/VibeDiffTests/RealRepoChecks.swift` holds measurements on a real repository; they run only with `VIBEDIFF_CHECK_REPO=<path>`, best in release (`swift test -c release`, with the flags from the Makefile).

`website/` is the website: plain HTML, CSS and a little JavaScript that load nothing from elsewhere. `.github/workflows/website.yml` publishes it to https://cuongnm63.github.io/VibeDiff/ with every push to `main` that changes it. It reads as one Claude Code session in large monospace type on dark, with few words: each section (`data-scene`) plays once when it comes into view, by the times in `scenes` of `script.js`, and stands finished without JavaScript or with reduced motion. Its pictures in `website/media` are of the real window with an invented repository, each in light and dark, and the README shows some of them; take them again after a visible change. `Tests/VibeDiffTests/SiteClips.swift` and `website/encode.swift` can film clips, which the website no longer shows. A release has to change the version and the download links in `website/index.html`.

## Structure

- `Sources/VibeDiffCore`: no UI. Git commands (`GitActions` those that change something), diff rows, syntax trees, search, file watching, and `ProjectModel`, the state of one window. `FileTree` holds all paths in one block of memory and finds folders by binary search, and files by name for a `FileQuery`; `ChangeFolder` is the tree of changes, `ScriptPackage` a `package.json` with scripts, `NodeInstallations` the installed Node.js versions and which one `.nvmrc` or a `NodeChoice` means. `CodeOutline` finds the blocks and definitions in a syntax tree, `CollapsedRows` takes closed blocks out of the rows, `CodeUsages` finds who uses a definition and what is unused (`mayBeUsed` when the search by name could miss a use), `CodeLinks` what a name in a file stands for, `CodeTargets` follows it through other files, `EnvironmentFiles` finds a variable in the `.env` files, `LineColors` colors what has no grammar here (shell scripts, YAML, `.env`) line by line and `ShellScript` says what starts a script, with `ModuleResolver` for the paths of imports, and `CommentMarks` how a comment looks in a file, or in a line of it. `BranchFolder` puts branches into folders by their names, `GitHistory` reads the log, what a commit changed and who wrote a line; `CommitGraph` places the lines between commits. `ReviewSource` finds out from the remotes where the pull requests are; `GitHubClient` (through `gh`), `GitLabClient` (`glab`) and `BitbucketClient` (`curl`) are the `ReviewClient`s that ask there, each through a `ReviewTool`, and `PullRequests` holds what they answer. `MergeOptions` is how a pull request can be merged and what is in the way. `KeychainToken` keeps the token for Bitbucket and the key for Linear, which `LinearClient` asks for issues (`LinearIssue.swift` holds what it answers).
- `Sources/VibeDiffCore`, Claude Code: `LoginEnvironment` reads the login shell's environment, `ClaudeLaunch` finds `claude` and makes its command line, `ClaudeMention` the text that ⌥⌘K, ⌘S and Add to Claude put in its input, `ClaudeAccount` asks `claude` about the login, `TranscriptHistory` finds which account has conversations in a project, `MarkdownDocument` splits Markdown into blocks, `LiveProcesses` tells which processes of a group still run.
- `Sources/VibeDiff`: AppKit. `ProjectWindowController` joins the three panes, `CodeView` draws the code, `UsageCounter` keeps its numbers of usages up to date, `CodeView+Caret` moves the caret, `CodeView+Edit` turns keys and input methods into a `TextEdit`, which `CodeViewController+Edit` shows and `ProjectModel.edit` saves, `MarkdownPage` covers the code with a Markdown file as it reads (a `ChatTextView` with `ChatMarkdown`, only there while it is shown), `StickyLines` keeps the first lines of `CodeView.scopes` at the top (whatever scrolls a row into view has to mind `coveredHeight`), `CodeViewController+Extend` grows the selection (`SyntaxTree.enclosing`), `CodeView+Links` finds the name below the pointer while Command is down, `ProjectWindowController+Links` goes there and back (`CodeTrail`), `ProjectWindowController+Files` finds, adds, reverts and deletes files, with the windows of `DiffPopup` (`FilesPopup` is one commit in a window, or the files of a pull request in its Diff page, where its lines are commented on, `DiffPreview` is a `CodeViewController` with a model that does nothing), `TerminalViewController` runs the shell, `ProjectTerminalView` opens the links in it and in scripts, `MainMenu` holds all shortcuts as they are at first and `Shortcuts` what the user made of them (name one in a tooltip with `Shortcuts.shared.tip`, never as text), `ShortcutField` takes new keys, `Tutorial` points at one place of the window after another (`TutorialStep`: where it is, and what has to be opened for it), with `TutorialShade` over the rest and a `TutorialBubble` beside it, `PullSheet` asks which branch to pull from and how, `ProjectWindowController+GitTasks` pull, submodules, stashes and what is done with a commit, `AppDelegate` opens the windows again that `OpenProjects` remembers, `QuietButton` shows the pointer on every button with a symbol (track it with `PointerArea`: a tooltip is a tracking area too, so `trackingAreas` is not empty before ours), `CodeView+Changes` marks the changes beside the whole file, which `ChangeViewController` shows after a click, or all of them without one, each an `OpenChange` in a gap below its lines (`CodeViewController+OpenChanges`), and `ChangeRuler` at the right edge, `ModeControl` chooses the ways to see them all, `HeaderButton` and `ActionButton` draw the buttons of the header themselves (the system makes their symbols black there), `DiskAccess` explains Full Disk Access, `ProjectWindowController+Git` the branch button with its menus and questions. `CommitView` is the message below the list of `ChangesViewController`, which knows the checked files and shows what is not committed, as a tree or as one list. `FilterListView` is the list that typing filters, shown in `DropdownPanel` (with `ActionPanel` beside the row below the pointer) below the header's buttons and in `WelcomeWindowController`; `RecentProjects` is the list of folders behind both, with their groups, and `RecentList` fills them; `BranchRows` and `SubmoduleRows` make the rows of branches. `SidebarViewController` shows the files or the changes, chosen with `IconStrip`, and below it `ScriptsViewController`; the other two choices are `ListScreen`s, which stand in place of the lists and the code of the project (`isInProject`, `showProject`; `ScreensViewController` shows one of the three), with the same chats beside them (`MainSplitViewController.show` opens the chat there also when it is hidden beside the project): the pull requests (`ReviewScreen`, `isReviewing`), and the issues of Linear (`IssueScreen`, `isOnIssues`), whose lists share `ListFrame` and `ListCell`; all but these two lists are `SidebarListController`s, which draw with `TreeListView`, which gets only the visible rows, replaces only those that changed and is as wide as the longest name. `ReviewMonitor` keeps the pull requests of one project up to date for all windows, `ReviewMonitors` knows them all, `PullRequestViewController` is one of them, with the pages Overview (`OverviewLayout`, one or two columns) and Diff (a `FilesPopup`), where `ReviewerPicker` asks people for a review, with `ThreadCard`s for what was said about lines, and `ProjectWindowController+Reviews` sends the answers. `LinearMonitor` keeps the issues for all windows, `IssueViewController` is one of them, made of the same parts as a pull request, `ProjectSettingsSheet` turns Linear on for one project and chooses its projects there (`LinearSettings` in `ProjectStore`), and `ProjectWindowController+Issues` connects Linear, starts the branch for an issue and shows that of the current branch in the header. `ScriptRunner` holds a window's scripts, `ScriptRun` one process with its terminal, `BottomPanelViewController` the tabs of terminals, scripts and git histories (`GitLogViewController`) below the code. `TabBar` draws these tabs, the chats' and those of `FileTabsViewController`, which follows the model's selection and holds only paths. `FloatingPanel` is the box with a field behind `SearchPanel` and `FileFinder`; `FileSwitcher` lists the open files while Control is held, and gets its keys from the window (`beforeEvent`). `ProjectStore` keeps what is remembered per project, `ClaudeAccounts` the accounts and `ProjectWindowController+Accounts` their list (`AccountPanel`), `AccountMonitor` what Claude Code last said about their logins; all settings go through `KeyValueStorage` to the `SettingsDatabase`.
- `Sources/VibeDiff`, chat: `RightPaneViewController` holds the tabs and beside them the account, `ClaudeTab` is one of them: `claude` run directly in a SwiftTerm terminal, its title from the terminal's. `ProcessTeardown` ends what a closed window leaves running.
- `Sources/CFileIcons`: the icons of Atom Material Icons in one packed file, made by `Resources/pack-file-icons.py`; see its `VERSIONS.md`. `FileIconPack` finds the icon for a name, `FileIcons` draws it once as a small bitmap.
- `Sources/CTreeSitter`: copied C sources of tree-sitter and the grammars. Do not edit them; versions are in `VERSIONS.md`.
- Flow: a file event, about 0.3 s of grouping, git in the background, `ProjectModel`, then the panes.

## Constraints

**Build**
- macOS 14.4 and arm64: menu subtitles need 14.4. Newer API goes behind `#available`, as hiding a toolbar item (macOS 15, `showToolbarItem`). Everything must build and pass its tests with Command Line Tools alone: no Xcode project, no Metal shaders.
- No SwiftUI `@State`: its macro ships only with Xcode. The app is pure AppKit.
- macOS ties permissions to the signature. An ad hoc one is new with every build, so macOS asks about folders again after each install; `make app` uses the certificate of `make identity` if it is there.
- No `Bundle.module`: it looks in the wrong place in a hand-made `.app`. Use `.embedInCode`.
- Pin exact library versions. A new library needs its license text in `LICENSES/`, which is copied into the app.

**Git**
- Always `/usr/bin/git`, run at the repository root, and for everything that only reads with `GIT_OPTIONAL_LOCKS=0`, so the app never blocks Claude's own git commands.
- `diff` always gets `--no-color --no-ext-diff --no-textconv`, so it never starts an outside program set up as diff or text converter.
- Run `git diff` on a copy of the index (`runOnIndexCopy`): it can write the index even without optional locks, and the file watcher would then react to our own reads. Copy the bytes, not an APFS clone, which is reported as a change of the original. Keep the original's times, or git misses edits made in the same second.
- Only `GitClient.change` runs commands that change a repository: commit, switch, merge, rebase, their `--continue` and `--abort`, fetch, push and those of `GitCommits` and `GitSubmodules`. They run with the repository's hooks and the login shell's environment, never with an option that discards work, a stash of their own accord or an editor window. The one that does discard is `revert` (`git restore --source=<commit>`): only after the user saw the changes and said so, only for those files and that commit, and after their present versions went to the Trash. Their output goes to a file: a program left running by a hook would hold a pipe open.
- Git replaces ignored files such as `.env` silently. `switch` gets `--no-overwrite-ignore`; merge and rebase ignore that option, so `refuseUntrackedFiles` looks first, for anything git does not track: what is ignored can change on the way. Not covered: a rebase that moves a new file into a folder the other branch renamed.
- A commit is `commit --only` with the chosen paths, so what else is staged stays staged. New files are added first, and taken back out of the index when the commit fails. `--only` reads the disk, so it would put back a file that only left the index: those are refused.
- A push asks the remote first (`pushPlan`), because tracking references can be old or missing, and does what that plan says, which the user confirmed: to the branch of the same name, forced only with `--force-with-lease=<branch>:<commit>`, never for `main`, `master` or the remote's default branch.
- `ProjectModel.fetchQuietly` is the only git command nobody asked for that uses the network: on the way into a project, to another branch or back to the window, at most every five minutes for a branch. It never asks for a login, says nothing when it fails, writes no `FETCH_HEAD`, and gives way to every other git action. Only `AppDelegate` turns it on (`fetchesQuietly`), so tests never reach a real remote.
- Full references as arguments, so no name can be read as an option; only `merge` gets the shortest unambiguous name, which its message shows. Lists of paths go through stdin or a file: `Process` throws an Objective-C exception, which ends the app, at 4,096 arguments.
- An answer to a question is used only for what the question was about: merge and rebase get the current branch's name, Continue and Abort the `operationID`.

- `GitCommits` changes commits, branches, tags and stashes, `GitSubmodules` pulls and brings submodules along. All get what the user was asked about (a commit, HEAD) and refuse when it is another one by now. A reset is `--soft` or `--keep`, never `--hard`; a commit in the middle is edited by `rebase -i` with a prepared list, copied in by `/bin/cp` as the editor. Stashes are found by their commit, not by their place.
- A submodule on a branch is being worked in: only a pull moves it, and only forward. Others follow with `submodule update`, never forced. A submodule at a commit is pulled by itself only when asked to: forward to the branch that `.gitmodules` names or the remote's default one, never past commits of its own (`moveForward`). `fileTree` lists the files of submodules too. `GitClient.repository(path)` is the submodule's own client; look for its `.git` first, or git finds the repository around it.

**Claude Code**
- A chat is Claude Code's own terminal window: `claude`, or `claude --continue`, started directly with the login shell's environment, in the repository's top folder. The app reads nothing of what it shows but the terminal's title, and puts text in its input only for ⌥⌘K, ⌘S, Add to Claude and Send to Claude: a `@` mention, a pull request or thread, or code as a bracketed paste, which Claude Code turns on. Control characters are taken out of what others wrote (`ClaudeMention`).
- Every chat tab has its own process, started when the tab is first shown in an open pane, and hung up when the tab or the window closes.
- An account (`ClaudeAccount`) is only a name and a `CLAUDE_CONFIG_DIR`; the app never reads or stores a login. `ClaudeAccounts.find` takes over `~/.claude-*` folders and `~/.claude` (as Main) at launch, `choose` gives a project without a choice the one it has conversations in, else Main; tests give it a home of their own. A chat keeps the account it began with, also in its restarts: the conversation is in that folder.
- The app never answers a question of Claude Code and never sets its permission mode: the person does that in its window.
- Tests never run the real `claude` and never use the user's account: they use stand-ins, `FakeClaude` for the terminal window. To run the app by hand, start it with `-ClaudePath <a fake claude>`.

**GitHub, GitLab, Bitbucket**
- Only through `gh api`, `glab api` and `/usr/bin/curl`, with the login shell's environment and outside the project; the app has no network code of its own. So no avatars are loaded either.
- `gh` and `glab` know the login, and the app never asks for or reads it. Bitbucket has no such program: its token is in the keychain, written and read through `security`, and goes to `curl` on the standard input as `oauth2-bearer`, which curl does not pass on to another host. Never as an argument, in a file, in a message or in a log.
- GitLab calls them merge requests, with `!12`. Text that names one uses `ReviewService.request` and `PullRequestID.label`.
- A server with an unknown name counts as GitLab if `glab` has a login for it (`glab config get user`, which asks no server).
- GitLab wants the number of an unchanged line in both versions, and `start_sha`; see `CodeLine`. Queries use only fields that its free edition has.
- Bitbucket counts requests per hour: mind that before asking for more, and more often.
- What is sent goes through a file, not the arguments, which every program can read. Only names that pass `ReviewTool.parts` become part of a path.
- A review names the commit that was on screen (`commit_id`), and `ReviewMonitor.send` reads the pull request again first: after a push in the meantime nothing is sent. GitLab gets it as `sha`; Bitbucket takes none. Approve, Request Changes and merging ask before. Besides them only comments and requests for a review are sent; on GitHub a request can name teams of the repository (`team_reviewers`, by slug). GitLab and Bitbucket take the whole list of reviewers, so it is read first, and Bitbucket gets title and description again, or it may empty them. Comments: on the whole, on lines (`CodeView+Comments`, `ThreadViewController`), and answers to threads, which can be resolved and opened again without a question.
- Merging (`ReviewMonitor.merge`) offers only what the repository allows, its usual way first, and only to who may merge (Bitbucket does not say who may). It reads the pull request again first, and GitHub and GitLab get the commit as `sha`. It never bypasses a rule, uses no merge queue and leaves the branch to the repository's own setting.
- Only pull requests of the repositories in the remotes are asked for (`ReviewSource.repositories`), so every project has its own `ReviewMonitor`.
- Nothing is asked before the list was opened once (`isUsed`), and often only for what can be seen while the app is in front. None of them has a push for an app without a server.
- The files of a pull request are read from the service, never fetched into the user's repository. A `FileRevision` with a `pullRequest` says so; local git may not know its commits.
- Texts from there can be written by anyone: they are only shown, links open for `http`, `https` and `mailto`.
- Tests use `FakeGitHub`, also as `glab` and `curl`, never the real programs, and a keychain file of their own.

**Linear**
- Only through `/usr/bin/curl` with a personal API key, kept and passed on as the token for Bitbucket is. It goes in `Authorization` as it is, without `Bearer`, and never with `--location`.
- A window shows and asks nothing of Linear unless its project has it on (`showsIssues`), which it has not at first: go through `issue(of:)` and `lookForIssue(of:)` there, not to the monitor.
- Nothing is asked, and the keychain not read, before a key was saved (`isConnected`). Then only for what can be seen while the app is in front: Linear counts requests and does not want to be polled often.
- An answer with HTTP 200 can hold `errors`.
- A word such as `utf-8` in the name of a branch looks like the number of an issue: only the keys of the teams tell (`LinearIssue.number`).
- Only `setState` and `comment` change something, each after a click of the user; a new branch changes no state.
- Texts are Markdown with `+++` sections, and the pictures need the login: `IssueLook.readable` makes titles and links of them. The rules for texts written by others hold here as well.
- Tests use `FakeGitHub("curl")` with `FakeLinear`, and a keychain file of their own.

**Scripts**
- A script is started directly, `<manager> run <name>` with the login shell's environment, never through a shell: a name must not become part of a command.
- Ending one signals its process group: SIGINT, SIGTERM after 2 seconds, then SIGKILL. A restart, and a new run after a closed tab, waits until the group is gone, because it may hold a port. Keep SwiftTerm's view until then: it ends the process at once when it goes.
- A shell script (`ScriptID(file:)`) is started by what its first line names, with its full path as the argument, in the top folder.
- Package manager and folder are looked up before every start, after the first list of packages was read.
- Node.js comes first on the script's `PATH` (`NodeVersion.applied`); no version manager is ever run. The choice is looked up at every start: that of the branch, of all branches, `.nvmrc` or `.node-version` from the package up, then what was chosen last. A version that is missing is said, never replaced by another one.
- After a switch to another branch, however it was made, `ProjectModel.followBranch` waits `settleTime` and compares the `package.json` and lock files of both tips; the window asks, and `installPackages` runs the manager's plain `install` (`ScriptID(installIn:)`) only where `node_modules` is there already, and never with the keyboard going to its terminal by itself.
- A click on a running script never restarts it. Tests use an invented `npm`, never a real one.

**Drawing**
- A label from `PullRequestLook.line` is cut when it gets narrow; `labelWithAttributedString` alone breaks the text between letters. `visibleRect` can be larger than `bounds`.
- `CTLineDraw` takes the context's color only if the text has `kCTForegroundColorFromContextAttributeName`. Without it the text is black.
- The cursor over the code is set with every move of the pointer and put back in `pointerLeft`. No cursor rectangle: it would also count below a panel.
- In `draw`, fill `bounds`, not `dirtyRect`: the dirty area can be the whole pane, and the view then keeps a bitmap of that size (17 MB on a large window).
- After a change to what `CodeView` shows, call `redraw()`, never `setNeedsDisplay(visibleRect)`: macOS keeps what was drawn outside, and it would scroll back into view as it was. Only what is visible is drawn at once.
- Only visible lines are laid out. Check new colors in light and dark.
- The window looks like WebStorm's Islands: every pane is an island (`becomeIsland`) on a `FrameView`, which goes on below the transparent toolbar and has the project's color at its top left, and the gaps are the dividers of an `IslandSplitView`.
- Text is 13 or 14 points, notes and hints 12, the code 14 as in WebStorm; nothing but badges is smaller.
- The Markdown page's text view must stay on TextKit 2 (`textLayoutManager != nil`): touching `layoutManager` or using `NSTextTable` switches it to TextKit 1 for good, which lays out the whole text.
- Boxes, borders, table lines and the small boxes around names in a sentence are drawn by `ChatLayoutFragment`, from the `ChatDecoration` of the paragraph.
- Its backgrounds are opaque: a translucent fill makes the layer commit rasterize on the CPU. It draws the selection itself, as a rendering attribute above them. Its text always ends with `ChatTextView.endMark`.

**Versions of the past**
- A `ChangedFile` with a `revision` is a file as a commit changed it. It is in no list, never reloads, and `id`, not `path`, tells it from the file on disk: compare with `id` whatever is kept per shown file.
- `log` gets `--no-show-signature`, `--no-ext-diff`, `--no-textconv`, `blame` gets `--no-textconv`, for the reason that `diff` does.

**Changes**
- `ProjectModel.files` is what Changes lists: without files git does not know (`showsUnversioned`, `unversioned`) and without `.idea` and `.vscode`, but always with conflicts. Use `allChanges` to say what git thinks of any file.

**Typing**
- Only the file on disk, in UTF-8 (`canEdit`, `Draft`): no version of the past, no removed line, no popup. The byte order mark, the line ends and the permissions stay.
- A letter is on screen at once: `FileDiff.applying` moves the changes, `SyntaxTree(_:after:in:)` parses only what changed. Git's own diff comes after the save, `saveDelay` after the last letter, and also before a git action, another file, another window and the end.
- `saveText` writes only over what was read (`Draft.disk`). If someone else wrote the file, nothing is replaced: `onUnsaved` asks. While text is not saved, no version from disk takes its place on screen (`accepts`).
- Undo steps (`EditHistory`) belong to one text: after a change by someone else there are none.
- Places in a text are UTF-8 offsets; `NSTextInputClient` counts in UTF-16. Vietnamese input needs marked text and replacement ranges.

**Rows**
- The first row of Files is the project itself (`TreeRow.rootID`, "/"). As a path it is empty: whatever takes the paths of rows has to mind it, above all Delete.
- What a tab needs to come back at once is kept: its diff in `KeptFiles`, its trees in `SyntaxColors.keep`, its numbers of usages in `UsageCounter`, its place in `CodeViewController`. All have limits and end with the tab (`forgetPlace`); git is asked again behind it.
- `CodeView.rows` is what is on screen. Anything that counts lines or changes with everything open, such as stepping and find, uses `CodeView.layout` (`all`, `origin(of:)`, `row(ofOrigin:)`).
- A row is not at `row * lineHeight`: there is a gap above each one that shows usages or has an open change above it (`CodeView+Hints`). Use `top(ofRow:)`, `y(ofRow:)`, `row(atY:)` and `position(atY:)`.

**Limits**
- App RAM at most 150 MB; a saved file on screen within 1 second; at most 8 ms of drawing per frame in a 10,000-line file (95th percentile, with the rasterization of our drawing); about 0% CPU when idle. Measure after a change to drawing, loading or watching, with the window visible: macOS slows hidden apps down.
- Files over 2 MB and binary files show a message. Lines over 2,000 characters are cut and not colored.

**Style**
- Everything is in English: code, comments, documents, commit messages and interface text.
- Few comments, one short line each, only where the code does not show the reason.
- Tests never use the real Trash: `ProjectModel.moveToTrash` is replaced. Tests first, with Swift Testing (`import Testing`), on temporary repositories with invented content.
- The repository is public: no private project names, local paths or personal data.
