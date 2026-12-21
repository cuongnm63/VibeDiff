# VibeDiff

A macOS app that shows the changes Claude Code makes in a git repository: files, changes and scripts on the left, a read-only diff in the middle with terminals and scripts below it, and on the right chats with Claude Code. It exists to use little RAM. The designs and their reasons are in `docs/superpowers/specs/`; what the app relies on in Claude Code's `stream-json` protocol is in `docs/claude-code-protocol.md`, with the recordings it cites.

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

Run `make test` before every commit. `Tests/VibeDiffTests/RealRepoChecks.swift` holds measurements on a real repository; they run only with `VIBEDIFF_CHECK_REPO=<path>`, best in release (`swift test -c release`, with the flags from the Makefile). `Tests/VibeDiffTests/ChatChecks.swift` measures the chat with the design's long conversation and renders the README's pictures; it runs only with `VIBEDIFF_CHECK_CHAT=1` and writes to `VIBEDIFF_CHECK_OUT`.

`website/` is the website: plain HTML, CSS and a little JavaScript that load nothing from elsewhere. `.github/workflows/website.yml` publishes it to https://cuongnm63.github.io/VibeDiff/ with every push to `main` that changes it. `Tests/VibeDiffTests/SiteClips.swift` films its clips with `VIBEDIFF_SITE_CLIPS=<folder>`, one test per run and in release, `website/encode.swift` makes the GIFs and stills from them. A release has to change the version and the two download links in `website/index.html`.

## Structure

- `Sources/VibeDiffCore`: no UI. Git commands (`GitActions` those that change something), diff rows, syntax trees, search, file watching, and `ProjectModel`, the state of one window. `FileTree` holds all paths in one block of memory and finds folders by binary search, and files by name for a `FileQuery`; `ChangeFolder` is the tree of changes, `ScriptPackage` a `package.json` with scripts, `NodeInstallations` the installed Node.js versions and which one `.nvmrc` or a `NodeChoice` means. `CodeOutline` finds the blocks and definitions in a syntax tree, `CollapsedRows` takes closed blocks out of the rows, `CodeUsages` finds who uses a definition and what is unused (`mayBeUsed` when the search by name could miss a use), `CodeLinks` what a name in a file stands for, `CodeTargets` follows it through other files, `EnvironmentFiles` finds a variable in the `.env` files, `LineColors` colors what has no grammar here (shell scripts, YAML, `.env`) line by line and `ShellScript` says what starts a script, with `ModuleResolver` for the paths of imports. `BranchFolder` puts branches into folders by their names, `GitHistory` reads the log, what a commit changed and who wrote a line; `CommitGraph` places the lines between commits. `ReviewSource` finds out from the remotes where the pull requests are; `GitHubClient` (through `gh`), `GitLabClient` (`glab`) and `BitbucketClient` (`curl`) are the `ReviewClient`s that ask there, each through a `ReviewTool`, and `PullRequests` holds what they answer. `KeychainToken` keeps the token for Bitbucket.
- `Sources/VibeDiffCore`, chat: `LoginEnvironment` reads the login shell's environment, `ClaudeLaunch` makes the command line, `ClaudeConnection` runs `claude` and moves JSON lines, `ClaudeMessages` holds the typed lines in and out, `ChatSession` is one conversation, `OpenConversations` knows all that are open, `ChatTranscript` and `ChatItem` what it shows, `ChatContext` the open file, the selected code and the pictures (`ChatImage`, made small and sent as image blocks) that go with a message, `TranscriptHistory` reads Claude Code's transcript files for Continue Last Conversation and `/resume`, `MarkdownDocument` splits answers into blocks, `LiveProcesses` tells which processes of a group still run.
- `Sources/VibeDiff`: AppKit. `ProjectWindowController` joins the three panes, `CodeView` draws the code, `UsageCounter` keeps its numbers of usages up to date, `CodeView+Caret` moves the caret, `MarkdownPage` covers the code with a Markdown file as it reads (a `ChatTextView`, only there while it is shown), `StickyLines` keeps the first lines of `CodeView.scopes` at the top (whatever scrolls a row into view has to mind `coveredHeight`), `CodeViewController+Extend` grows the selection (`SyntaxTree.enclosing`), `CodeView+Links` finds the name below the pointer while Command is down, `ProjectWindowController+Links` goes there and back (`CodeTrail`), `ProjectWindowController+Files` finds, adds, reverts and deletes files, with the windows of `DiffPopup` (`FilesPopup` is one commit or the files of a pull request, where its lines are commented on, `DiffPreview` is a `CodeViewController` with a model that does nothing), `TerminalViewController` runs the shell, `ProjectTerminalView` opens the links in it and in scripts, `MainMenu` holds all shortcuts, `AppDelegate` opens the windows again that `OpenProjects` remembers, `QuietButton` shows the pointer on every button with a symbol (track it with `PointerArea`: a tooltip is a tracking area too, so `trackingAreas` is not empty before ours), `ModeControl` chooses how changes are shown, `HeaderButton` and `ActionButton` draw the buttons of the header themselves (the system makes their symbols black there), `DiskAccess` explains Full Disk Access, `ProjectWindowController+Git` the branch button with its menus and questions. `CommitView` is the message below the list of `ChangesViewController`, which knows the checked files. `FilterListView` is the list that typing filters, shown in `DropdownPanel` (with `ActionPanel` beside the row below the pointer) below the header's buttons and in `WelcomeWindowController`; `RecentProjects` is the list of folders behind both, with their groups, and `RecentList` fills them. `SidebarViewController` shows one of three lists, chosen with `IconStrip`, and below it `ScriptsViewController`; all but `ReviewsViewController` are `SidebarListController`s, which draw with `TreeListView`, which gets only the visible rows, replaces only those that changed and is as wide as the longest name. `ReviewMonitor` keeps the pull requests of one project up to date for all windows, `ReviewMonitors` knows them all, `PullRequestViewController` is one of them, where `ReviewerPicker` asks people for a review, in a tab in front of the files that covers the code, and `ProjectWindowController+Reviews` sends the answers. `ScriptRunner` holds a window's scripts, `ScriptRun` one process with its terminal, `BottomPanelViewController` the tabs of terminals, scripts and git histories (`GitLogViewController`) below the code. `TabBar` draws these tabs, the chats' and those of `FileTabsViewController`, which follows the model's selection and holds only paths. `FloatingPanel` is the box with a field behind `SearchPanel` and `FileFinder`; `FileSwitcher` lists the open files while Control is held, and gets its keys from the window (`beforeEvent`). `ProjectStore` keeps what is remembered per project, `ClaudeAccounts` the accounts and `ProjectWindowController+Accounts` their menu, `AccountMonitor` what Claude Code last said about their logins and plan usage; all settings go through `KeyValueStorage` to the `SettingsDatabase`.
- `Sources/VibeDiff`, chat: `RightPaneViewController` holds the tabs, `ChatViewController` is one of them and owns its frame clock, `ChatTextView` is the one TextKit 2 view of the conversation, `ChatRenderer` and `ChatMarkdown` turn items into text (tool calls in a row are one item, `ToolSummary.group`; `ChatCode` boxes and colors code; tables cut their cells into lines for the width of the pane, so a new width renders them again), `ChatCards`, `PermissionCardView`, `QuestionCardView` and `PlanCardView` are the cards, `ChatInputView` and `SlashCommandMenu` the input, `ResumeMenu` the earlier conversations (`/resume` is the app's own: Claude Code has it only in its terminal window), `ChatProblemView` the problems, `ProcessTeardown` ends what a closed window leaves running.
- `Sources/CFileIcons`: the icons of Atom Material Icons in one packed file, made by `Resources/pack-file-icons.py`; see its `VERSIONS.md`. `FileIconPack` finds the icon for a name, `FileIcons` draws it once as a small bitmap.
- `Sources/CTreeSitter`: copied C sources of tree-sitter and the grammars. Do not edit them; versions are in `VERSIONS.md`.
- Flow: a file event, about 0.3 s of grouping, git in the background, `ProjectModel`, then the panes.
- Chat flow: a stdout line read on its own thread, decoded there, `ChatSession` on the main thread, then the changes are drawn once per display frame.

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
- Only `GitClient.change` runs commands that change a repository: commit, switch, merge, rebase, their `--continue` and `--abort`, fetch and push. They run with the repository's hooks and the login shell's environment, never with an option that discards work, a stash or an editor. The one that does discard is `revert` (`git restore --source=<commit>`): only after the user saw the changes and said so, only for those files and that commit, and after their present versions went to the Trash. Their output goes to a file: a program left running by a hook would hold a pipe open.
- Git replaces ignored files such as `.env` silently. `switch` gets `--no-overwrite-ignore`; merge and rebase ignore that option, so `refuseUntrackedFiles` looks first, for anything git does not track: what is ignored can change on the way. Not covered: a rebase that moves a new file into a folder the other branch renamed.
- A commit is `commit --only` with the chosen paths, so what else is staged stays staged. New files are added first, and taken back out of the index when the commit fails. `--only` reads the disk, so it would put back a file that only left the index: those are refused.
- A push asks the remote first (`pushPlan`), because tracking references can be old or missing, and does what that plan says, which the user confirmed: to the branch of the same name, forced only with `--force-with-lease=<branch>:<commit>`, never for `main`, `master` or the remote's default branch.
- Full references as arguments, so no name can be read as an option; only `merge` gets the shortest unambiguous name, which its message shows. Lists of paths go through stdin or a file: `Process` throws an Objective-C exception, which ends the app, at 4,096 arguments.
- An answer to a question is used only for what the question was about: merge and rebase get the current branch's name, Continue and Abort the `operationID`.

**Claude Code**
- The command line is exactly `claude -p --input-format stream-json --output-format stream-json --verbose --permission-prompt-tool stdio --include-partial-messages`, plus one of `--session-id`, `--resume`, `--continue`.
- Every line written to `claude`'s stdin comes from `JSONEncoder` on typed values, written whole, from one serial queue: one broken line ends its process. Stop sends `interrupt`, never SIGINT.
- Unknown message kinds and fields are skipped, never fatal.
- Every chat tab has its own process, started when the tab is first shown. Two chats never resume the same conversation, also in two windows (`OpenConversations`).
- An account (`ClaudeAccount`) is only a name and a `CLAUDE_CONFIG_DIR`; the app never reads or stores a login. `ClaudeAccounts.find` takes over `~/.claude-*` folders and `~/.claude` (as Main) at launch, `choose` gives a project without a choice the one it has conversations in, else Main; tests give it a home of their own. A chat keeps the account it began with, also in its restarts: the conversation is in that folder.
- Plan usage comes from `claude -p /usage` (`ClaudeLaunch.usage`), a process of its own outside the project, without hooks, MCP servers or a saved session, at most every 5 minutes for each account and only next to a chat that runs. The control request `get_usage` would be simpler, but Claude Code marks it as internal. In tests `AccountMonitor` asks nothing by itself.
- The app never answers a permission question by itself. Of the modes it offers, stores and sends only Ask, Accept Edits, Plan and Auto, where Claude Code's own checks decide; never `bypassPermissions` or `dontAsk`. `ChatChoices` keeps the mode and model chosen last, and `ChatSession` sends them right after `initialize`.
- Tests never run the real `claude` and never use the user's account: they use the recordings in `Tests/Fixtures/ClaudeCode/` and the fake `claude` (`FakeClaude`). Record again with `Tests/Fixtures/ClaudeCode/recorder/`, which drives the real CLI against a local stand-in for the Messages API, and clean the recordings with its `make_fixtures.py`. To run the app by hand, start it with `-ClaudePath <a fake claude>`.

**GitHub, GitLab, Bitbucket**
- Only through `gh api`, `glab api` and `/usr/bin/curl`, with the login shell's environment and outside the project; the app has no network code of its own. So no avatars are loaded either.
- `gh` and `glab` know the login, and the app never asks for or reads it. Bitbucket has no such program: its token is in the keychain, written and read through `security`, and goes to `curl` on the standard input as `oauth2-bearer`, which curl does not pass on to another host. Never as an argument, in a file, in a message or in a log.
- GitLab calls them merge requests, with `!12`. Text that names one uses `ReviewService.request` and `PullRequestID.label`.
- A server with an unknown name counts as GitLab if `glab` has a login for it (`glab config get user`, which asks no server).
- GitLab wants the number of an unchanged line in both versions, and `start_sha`; see `CodeLine`. Queries use only fields that its free edition has.
- Bitbucket counts requests per hour: mind that before asking for more, and more often.
- What is sent goes through a file, not the arguments, which every program can read. Only names that pass `ReviewTool.parts` become part of a path.
- A review names the commit that was on screen (`commit_id`), and `ReviewMonitor.send` reads the pull request again first: after a push in the meantime nothing is sent. GitLab gets it as `sha`; Bitbucket takes none. Approve and Request Changes ask before. Besides them only comments and requests for a review are sent. GitLab and Bitbucket take the whole list of reviewers, so it is read first, and Bitbucket gets title and description again, or it may empty them. Comments: on the whole, on lines (`CodeView+Comments`, `ThreadViewController`), and answers to threads.
- Only pull requests of the repositories in the remotes are asked for (`ReviewSource.repositories`), so every project has its own `ReviewMonitor`.
- Nothing is asked before the list was opened once (`isUsed`), and often only for what can be seen while the app is in front. None of them has a push for an app without a server.
- The files of a pull request are read from the service, never fetched into the user's repository. A `FileRevision` with a `pullRequest` says so; local git may not know its commits.
- Texts from there can be written by anyone: they are only shown, links open for `http`, `https` and `mailto`.
- Tests use `FakeGitHub`, also as `glab` and `curl`, never the real programs, and a keychain file of their own.

**Scripts**
- A script is started directly, `<manager> run <name>` with the login shell's environment, never through a shell: a name must not become part of a command.
- Ending one signals its process group: SIGINT, SIGTERM after 2 seconds, then SIGKILL. A restart, and a new run after a closed tab, waits until the group is gone, because it may hold a port. Keep SwiftTerm's view until then: it ends the process at once when it goes.
- A shell script (`ScriptID(file:)`) is started by what its first line names, with its full path as the argument, in the top folder.
- Package manager and folder are looked up before every start, after the first list of packages was read.
- Node.js comes first on the script's `PATH` (`NodeVersion.applied`); no version manager is ever run. The choice is looked up at every start: that of the branch, of all branches, `.nvmrc` or `.node-version` from the package up, then what was chosen last. A version that is missing is said, never replaced by another one.
- A click on a running script never restarts it. Tests use an invented `npm`, never a real one.

**Drawing**
- `CTLineDraw` takes the context's color only if the text has `kCTForegroundColorFromContextAttributeName`. Without it the text is black.
- The cursor over the code is set with every move of the pointer and put back in `pointerLeft`. No cursor rectangle: it would also count below a panel.
- In `draw`, fill `bounds`, not `dirtyRect`: the dirty area can be the whole pane, and the view then keeps a bitmap of that size (17 MB on a large window).
- Only visible lines are laid out. Check new colors in light and dark.
- The chat text view must stay on TextKit 2 (`textLayoutManager != nil`): touching `layoutManager` or using `NSTextTable` switches it to TextKit 1 for good, which lays out the whole conversation. A test checks it.
- Boxes, borders, table lines and the small boxes around names in a sentence are drawn by `ChatLayoutFragment`, from the `ChatDecoration` of the paragraph.
- Chat backgrounds are opaque: a translucent fill makes the layer commit rasterize on the CPU, about 50 ms for one bubble. The chat draws the selection itself, as a rendering attribute above them. The chat text always ends with `ChatTextView.endMark`, so an item put in below does not lay out the one above again.

**Versions of the past**
- A `ChangedFile` with a `revision` is a file as a commit changed it. It is in no list, never reloads, and `id`, not `path`, tells it from the file on disk: compare with `id` whatever is kept per shown file.
- `log` gets `--no-show-signature`, `--no-ext-diff`, `--no-textconv`, `blame` gets `--no-textconv`, for the reason that `diff` does.

**Changes**
- `ProjectModel.files` is what Changes lists: without files git does not know (`showsUnversioned`, `unversioned`) and without `.idea` and `.vscode`, but always with conflicts. Use `allChanges` to say what git thinks of any file.

**Rows**
- `CodeView.rows` is what is on screen. Anything that counts lines or changes with everything open, such as stepping and find, uses `CodeView.layout` (`all`, `origin(of:)`, `row(ofOrigin:)`).
- A row is not at `row * lineHeight`: there is a gap above each one that shows usages (`CodeView+Hints`). Use `top(ofRow:)`, `y(ofRow:)`, `row(atY:)` and `position(atY:)`.

**Limits**
- App RAM at most 150 MB, also with the chat's long conversation; a saved file on screen within 1 second; at most 8 ms of drawing per frame in a 10,000-line file, and in the chat while scrolling or streaming (95th percentile, with the rasterization of our drawing); a streamed delta on screen within one frame: from its line arriving on stdout to the end of the frame that draws it, 95th percentile at most 16.7 ms; about 0% CPU when idle. Measure after a change to drawing, loading or watching, with the window visible: macOS slows hidden apps down.
- Two chat figures miss these targets and were accepted: drawing while streaming, p95 10.4 ms against 8 ms, only while one long paragraph grows; a delta from stdout to the end of its frame, p95 about 22 ms against 16.7 ms, while every delta is drawn by the next frame. The chat figures were taken on a locked screen with a 60 Hz timer in place of the display link: they still need a check on a live display.
- Files over 2 MB and binary files show a message. Lines over 2,000 characters are cut and not colored.

**Style**
- Everything is in English: code, comments, documents, commit messages and interface text.
- Few comments, one short line each, only where the code does not show the reason.
- Tests never use the real Trash: `ProjectModel.moveToTrash` is replaced. Tests first, with Swift Testing (`import Testing`), on temporary repositories with invented content.
- The repository is public: no private project names, local paths or personal data.
