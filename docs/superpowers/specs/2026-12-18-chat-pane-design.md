# Chat Pane Design

Status: decisions 1–12 below were taken with the user on 2026-12-18. Items marked *(proposed)* are calls Claude made while writing this document; they stand unless the user changes them during review.

## Why

The right pane runs `claude` in a terminal. That works, but a terminal is the wrong shape for the job VibeDiff does: a file Claude changed is a path in scrolling text instead of a link to its diff, permission questions are keyboard menus that are easy to answer by accident, and long answers lose their formatting. The user asked for a native chat like the Claude desktop app, in the same window as the diff.

Claude Code can be driven as a program: `claude -p` with `stream-json` on stdin and stdout keeps one conversation open across many turns and asks the host for permissions. VibeDiff can start that process and draw the conversation with AppKit, so the chat stays as light as the rest of the app.

## Goals

- Talk to Claude Code in the right pane without a terminal: send messages, read streamed answers with formatting, answer permission questions with buttons.
- See what Claude did as compact tool lines, and open a changed file's diff in the middle pane with one click.
- Keep the app within its existing limits: at most 150 MB, about 0% CPU when idle, nothing on the main thread that the user can feel.
- Keep the terminal one click away for everything the chat does not do (login, `/config`, other programs).

## Non-goals (this version)

Images and file attachments, voice, several conversations per window, a browser for old conversations, editing or resending earlier messages, a login flow, and any setting the app changes on the user's behalf.

## Anti-goals

- **No second heavy runtime.** No web view, no Node, no Python. The only extra process is `claude` itself, which the terminal ran anyway.
- **No silent approvals.** The app never answers a permission question by itself, never starts Claude Code in a mode that skips questions, and never offers one in its own controls.
- **No crash on a new CLI.** Claude Code changes often. An unknown message is skipped, never fatal.
- **No second `claude` started by itself.** The terminal no longer types `claude` when it opens.

**It is a failure** if the chat looks native but stutters while text streams, grows without bound in a long session, leaves `claude` processes behind, or ever writes a broken line to Claude Code (one broken line ends its process).

## Decisions

1. **Chat is the default content of the right pane.** A Chat | Terminal control at the top of the pane switches it per window; the last choice is remembered for new windows like the other layout state. The terminal starts only when it is first shown, as a plain login shell that does not type `claude`. ⌘J hides the whole pane as today. *(proposed)* ⇧⌘J switches between Chat and Terminal; ⌘3 focuses whichever is shown.
2. **The app starts Claude Code itself**, one process per window, many turns:
   `claude -p --input-format stream-json --output-format stream-json --verbose --permission-prompt-tool stdio --include-partial-messages`
   in the repository root (the opened folder when it is not a repository), with the user's login shell environment so `claude` is found on their PATH (see "Starting the process").
   *(proposed)* A new conversation also gets `--session-id <uuid>` chosen by the app, so the app knows the id before the first answer and can resume it after a crash.
3. **Permissions are always asked in the chat** as cards: Allow, Allow Always (sends the CLI's own `permission_suggestions` back), Deny with an optional reason. AskUserQuestion shows its options as buttons. Plan approval shows the plan. Nothing is allowed by the app on its own. A cancel request from Claude Code removes the card.
4. **Rendering is AppKit only**: no web view, no SwiftUI `@State`. Markdown is parsed with Foundation's `AttributedString(markdown:)` with full syntax, and its presentation intents are turned into paragraphs, lists, quotes, headings, code blocks and tables. Code blocks in JavaScript, TypeScript, JSX, TSX, CSS, SCSS and JSON are colored with the existing tree-sitter colors. Text can be selected and copied. Only what is near the screen is laid out.
5. **Tool calls are compact single lines** ("Edit src/a.ts", "Bash: npm test", "Read 3 files") that expand to show input and result. A file that a tool changed is a link that opens its diff in the middle pane through `ProjectModel`.
6. **Partial text streams in.** Stop sends the `interrupt` control request, never SIGINT (SIGINT ends the process). Return sends, Shift-Return adds a line. Typing `/` at the start offers the slash commands from the `initialize` response. The permission mode and the model can be changed under the input (`set_permission_mode`, `set_model`).
7. **A new window starts a new conversation.** File › Continue Last Conversation resumes the most recent conversation of this folder and shows its earlier messages from the transcript file, best effort: when it cannot be read, one line says so and the conversation continues anyway.
8. **Clear messages for every failure**: `claude` not found, not logged in, process ended, unreadable output. The app never logs in: the message offers to switch to the terminal, where the user types `claude auth login`. After a crash the chat offers to restart with `--resume`.
9. **Every line written to stdin is produced by `JSONEncoder` from typed values.** Unknown message kinds and unknown fields are ignored.
10. **Out of scope**: images, attachments, voice, several conversations per window, history browser, editing earlier messages.
11. **Targets**: the app at most 150 MB with a long conversation (defined under Success criteria); `claude` (about 150–170 MB) reported separately; about 0% CPU when idle; a streamed piece of text on screen within one frame.
12. **Tests never use the real model or the user's account.** They use the recorded fixtures, cleaned of personal data, and a fake `claude` executable. A check against the real model is a manual step for the user after logging in.

## Approaches considered

| Approach | Verdict |
|---|---|
| **Native AppKit chat over `stream-json`** | **Chosen.** One extra process that the terminal ran anyway. Full control over permissions, links to diffs and memory. The protocol is undocumented in places, so it is pinned by recorded fixtures and parsed leniently. |
| Keep the terminal only | No work and no protocol risk, but none of the goals: no links to diffs, keyboard permission menus, no formatting control. Kept as the second choice of the pane. |
| Embedded web view (WKWebView) with a web chat UI | Fastest way to good-looking markdown, but WebKit adds its own processes and roughly 100 MB or more, against the reason VibeDiff exists. |
| Agent SDK (TypeScript or Python) as a bridge | The SDKs speak the same `stream-json` protocol to the same CLI. Using one adds a Node or Python runtime, a second process and a bridge protocol, for typed messages we can write ourselves. |

Within the chosen approach, two ways to draw the conversation were compared *(proposed)*:

| Drawing | Verdict |
|---|---|
| **One TextKit 2 `NSTextView`** holding the whole conversation | **Chosen.** TextKit 2 lays out only the viewport. Selection across messages, copy, find and accessibility come with it. Streaming appends at the end of the text storage. Bubbles and code backgrounds are drawn by a custom `NSTextLayoutFragment`; cards are attachment views. Risk: anything that touches `layoutManager` or `NSTextTable` silently switches the view to TextKit 1, which lays out everything. A test checks that it never happens. |
| `NSTableView` with one row per message | Also lays out only visible rows, but selection stops at row edges and every row height must be measured up front and again after every width change. |

## The protocol it rests on

`docs/claude-code-protocol.md` has the full reference with evidence. The facts this design depends on, measured on Claude Code 2.1.352 against a local stand-in for the Messages API:

| Fact | Consequence | Risk |
|---|---|---|
| One `-p` process serves many turns; each turn starts with `system/init` and ends with `result`. Nothing is printed before the first input. | Busy from sending to `result`. Send `initialize` at start to fill the slash menu and model list. | Low |
| `can_use_tool` control requests arrive only with `--permission-prompt-tool stdio` (an undocumented value; the Agent SDK uses it). Without it, everything that needs approval is denied. | The flag is mandatory. A test checks the argument list. | **Medium**: undocumented. If a release drops it, every tool that needs approval fails; the chat shows the `system/permission_denied` notes and points to the terminal. |
| One `assistant` line per content block, sent before that block's `content_block_stop`; stream deltas are keyed by `api_message_id` and block `index`. | Streamed text is replaced by the final block of the same message and open index. | Low |
| A line on stdin that is not JSON kills the process at once. | Only `JSONEncoder` writes, on one serial queue, whole lines only. | Low once enforced |
| `interrupt` ends the turn and keeps the process; SIGINT ends the process; SIGTERM loses the partial reply; EOF lets the current turn finish. | Stop uses `interrupt`. Closing uses interrupt, EOF, then signals (see Lifecycle). | Low |
| A pending permission is withdrawn with `control_cancel_request` when the turn is interrupted. | Remove the card. | Low |
| API errors arrive as `result` with `subtype: "success"` and `is_error: true`; not logged in adds `error: "authentication_failed"` to a synthetic assistant message. | Decide on `is_error`, not on `subtype`. | **Medium**: login messages for subscription accounts were not recorded; an expired login was seen only as result text. |
| Resuming prints no history. The transcript lives in `<config>/projects/<cwd with every character except A–Z, a–z, 0–9 replaced by ->/<session-id>.jsonl`; names over 200 characters are cut to 200 and get `-<hash>` appended. | History is read from the file, off the main thread, as best effort. | **High**: the file format is internal. Failure only loses old messages on screen, never the conversation. |
| `claude` RSS is about 150 MB after one turn, 172 MB after nine. | Start it only when the chat is first shown. | Low |

## Starting the process

- **Environment** *(proposed)*: once per app run, the user's login shell is run as `<shell> -l -i -c "/usr/bin/printf '\0VIBEDIFF-ENV\0'; /usr/bin/env -0"` with stdin from `/dev/null` and a 5-second limit, and the variables after the marker are used. This reads `.zshrc` and `config.fish` as the terminal does, so `PATH`, `ANTHROPIC_*` and `CLAUDE_CONFIG_DIR` are the same as in the user's terminal. It took 0.06–0.19 s with zsh and fish, without a terminal. `ShellEnvironment` then removes `CLAUDECODE` and `CLAUDE_CODE_*`. If the shell fails or times out, the app's own environment is used and `claude` may not be found; that case has its own message.
- **Executable**: the first executable `claude` on that `PATH`. Not found: the "not found" message, no process. *(proposed)* The user default `ClaudePath` (`defaults write com.cuongnguyen.VibeDiff ClaudePath <path>`, or `-ClaudePath <path>` at launch) names the executable instead; it helps when `claude` lives outside the shell's PATH, and it lets builders run the real app against the fake `claude` instead of the user's account.
- **Folder**: the repository root from `git rev-parse` (through `GitClient`), or the opened folder.
- **Process** *(proposed)*: started with `posix_spawn` in its own process group, with all other file descriptors closed, so that closing a window can end `claude` and the commands it started, and so the terminal's descriptors never leak into it.
- **When**: when the chat is first shown, not when the window opens behind a hidden pane or a Terminal choice.

## Screen

```
┌ coffee-shop ────────── [Uncommitted ▾] ── [Unified | Split | Full file] ┐
├ Changes (3) ───┬ src/auth/login.ts  +12 −4 ──┬ [ Chat | Terminal ] ──────┤
│ src/auth       │ 10   10    const user = ... │             ╭───────────╮ │
│  M login.ts    │ 11       - if (a) {         │             │ fix the   │ │
│  A token.ts    │      11  + if (a && b) {    │             │ login bug │ │
│ src/ui         │ ⋯ 48 unchanged lines ⋯      │             ╰───────────╯ │
│  D old.scss    │ 60   60    return user      │ The check ignored `b`.    │
│                │                             │ ✓ Read 3 files          › │
│                │                             │ ✓ Edit src/auth/login.ts  │
│                │                             │ ┌ Bash: npm test ───────┐ │
│                │                             │ │ Run the unit tests    │ │
│                │                             │ │ Reason (optional) ___ │ │
│                │                             │ │ [Allow] [Allow Always]│ │
│                │                             │ │ [Deny]                │ │
│                │                             │ └───────────────────────┘ │
│                │                             │ 4.2 s                     │
│                │                             ├───────────────────────────┤
│                │                             │ Message Claude            │
│                │                             │ [Ask ▾] [Opus ▾]   [Send] │
└────────────────┴─────────────────────────────┴───────────────────────────┘
```

- **User messages** sit in a rounded bubble on the right; **answers** use the full width without a bubble. Body text is the system font at 13 pt; code is JetBrains Mono or SF Mono at 12 pt on a tinted background. Code wraps instead of scrolling sideways *(proposed)*.
- **Tool lines** show a status symbol (running, done, failed, denied), the summary, and a disclosure arrow. File paths inside the repository are links.
- **Cards** (permission, question, plan) are boxed and stay until answered or withdrawn, then shrink to one line ("Allowed Bash: npm test", "Denied Write a.txt: use b.txt").
- **Notes** in small grey text: interrupted, command output (`/cost`, `/model`), retries, compaction, background agents, warnings.
- **Turn footer**: duration; the session cost when Claude Code reports one above zero *(proposed)*.
- **Input**: grows from one to eight lines. Under it, the permission mode (Ask, Accept Edits, Plan) and the model (from `initialize`), and Send, which becomes Stop while a turn runs.

## Behavior

**Streaming.** The reader thread hands decoded messages to the main thread. Text deltas for the open block are collected and applied once per display frame, so a delta is drawn at the next frame. While a block streams, its markdown is parsed again each frame (an unclosed code fence simply runs to the end); code colors are added when the block is complete *(proposed)*.

**Sending while busy.** Allowed: Claude Code queues the message and runs it after the current turn. The bubble shows "Queued" until its turn starts. Stop interrupts the current turn only; queued messages still run, as the CLI does.

**Tool lines** *(proposed for the exact wording and grouping)*:

| Tool | Line |
|---|---|
| Read | `Read src/a.ts`; consecutive reads: `Read 3 files` |
| Edit, MultiEdit, Write, NotebookEdit | `Edit src/a.ts`, `Write src/a.ts`, with the path as a link |
| Bash | `Bash: npm test` (first line of the command, cut at 80 characters) |
| Grep, Glob | `Search "pattern"`, `Find "*.ts"`; consecutive ones are counted like reads |
| Task / Agent | `Agent: <description>`; its own messages nest inside when expanded |
| WebFetch, WebSearch | `Fetch example.com`, `Search the web: <query>` |
| anything else, MCP tools | the tool's display name and its first text argument |

Expanded, a line shows the input (the command for Bash, the changed lines for Edit, otherwise indented JSON) and the result text. A file link opens the file's diff when it is in the list of changes and the whole file otherwise. Paths are compared after resolving symbolic links; a path outside the repository is plain text. Bash commands get no links: which files they touched is unknown.

**Permission cards.** Title: the tool line ("Bash: npm test", "Write a.txt"); then the CLI's `description`, the blocked path if any, and the input as on an expanded tool line. Allow sends the input back unchanged. Allow Always sends `permission_suggestions` unchanged, and the card says in one line what that does, for example "Accept edits for the rest of this session" or "Always allow `Bash(npm test)` in this project (writes .claude/settings.local.json)"; the button is hidden when there are no suggestions. Deny sends the reason, or "The user denied this request." *(proposed)* No key approves a card: Return belongs to the input *(proposed)*.

**AskUserQuestion.** Each question shows its header and options as buttons (check boxes when `multiSelect`), plus an "Other" field. A single single-choice question is answered by one click; otherwise Submit sends all answers, keyed by question text, multiple choices joined with ", ". Skip denies with "The user did not answer." *(proposed)*

**Plan approval.** The plan is rendered as markdown. Approve and Accept Edits / Approve (`setMode` `acceptEdits` or `default`, session) / Keep Planning with an optional comment (deny with the comment).

**Slash commands.** A list above the input, filtered by what follows `/`, from `initialize.commands` (name, aliases, argument hint, description). Up and Down choose, Tab or Return completes to `/name `, Esc closes. The text is sent as an ordinary message. `/clear` adds a divider "New conversation" and the app switches to the new session id; `/compact` adds a divider and collapses the summary.

**Mode and model.** The mode menu offers Ask (`default`), Accept Edits and Plan; a mode set elsewhere (for example in the user's settings) is shown by its name but not offered *(proposed)*. The model menu lists `initialize.models` by display name. Both follow `system/status` and `system/init`, so `/model` typed by hand is reflected.

**Continue Last Conversation** *(proposed for how the session is found)*: the app picks the newest transcript in the folder's project directory (exact name, or for long paths the 200-character prefix whose transcript `cwd` matches), shows its messages, and starts with `--resume <id>`. With no readable transcript it starts with `--continue` and shows "Earlier messages could not be shown."

## Lifecycle and errors

| Situation | What the pane shows | Then |
|---|---|---|
| `claude` not on PATH | "Claude Code was not found. Install it, or check that your shell's PATH includes it." with Show Terminal and Try Again | Try Again reads the environment again |
| Not logged in (`authentication_failed`, `no_credential`, or a result text about login) | "Claude Code is not logged in. Run `claude auth login` in the terminal, then send your message again." with Show Terminal | The next send restarts the process with `--resume` *(proposed)*, in case the old one kept stale credentials |
| API error with `is_error` | The error text in an error-styled note, with Try Again (sends the last message again) | Conversation continues |
| `system/api_retry` | "Retrying (1 of 2)…" while it lasts | — |
| Process ends unexpectedly | "Claude Code stopped (exit code 1)." with the last 20 lines of its error output, expandable, and Restart | Restart uses `--resume <session id>`, or starts fresh when no turn ever ran |
| Resume target missing (`startup_failure_reason: resume_target_not_found`) | "The earlier conversation could not be found. This is a new one." | New process with a new session id |
| A stdout line that is not JSON | One note per turn, "Claude Code printed output the app could not read", expandable to the lines (at most 64 KB) *(proposed)* | Ignored otherwise |
| A known message with missing fields, or an unknown type | Nothing | Skipped |
| Open cards when the process ends | Cards become "Not answered: Claude Code stopped." | — |

**Closing a window or quitting** *(proposed)*: if a turn runs or a card is open, the window asks first, as it does today for a running terminal command ("Claude is still working. Closing the window stops it."). Then: `interrupt` if a turn runs, close stdin, SIGTERM to the process group after 2 seconds, SIGKILL 0.5 seconds later if anything is left. Quitting waits at most for those 2.5 seconds, and only while something is alive.

**Memory policy** *(proposed)*: tool inputs and results are kept up to 16 KB each for display ("… 1.2 MB more not shown"); the full text stays in Claude Code's own transcript. Raw JSON lines are never kept. A stdout line over 32 MB is dropped with a note.

**Links in answers** open in the browser on click only, and only for `http`, `https` and `mailto` *(proposed)*. Images in markdown show their alt text; nothing is downloaded.

## Security

- The chat writes nothing to the repository itself. "Allow Always" can make Claude Code write `.claude/settings.local.json`; the card says so before the click.
- Project hooks in `.claude/settings.json` run even in a folder the user never trusted (observed). This is Claude Code's behavior and the same in the terminal; README says so.
- The child environment is the user's own shell environment minus Claude Code's own nesting variables; nothing is added.

## Success criteria

**Long conversation** (used for the RAM and drawing figures): 200 turns, each a 300-character message, a 2,000-character markdown answer with a 40-line TypeScript code block, and 5 tool calls with 8 KB results each; about 0.5 MB of visible text and 8 MB of tool output. It is generated, replayed by the fake `claude`, and loaded once more as history through Continue Last Conversation.

| Measure | Target |
|---|---|
| App RAM (`footprint`) with the long conversation, after scrolling from top to bottom and opening 20 tool lines, a 1,000-line file open in the middle | ≤ 150 MB |
| The same after loading the conversation as history | ≤ 150 MB |
| A streamed delta: from the line arriving on stdout to the end of the frame that draws it | 95th percentile ≤ 16.7 ms over 1,000 deltas |
| Drawing per frame while scrolling the long conversation or streaming | 95th percentile ≤ 8 ms |
| App CPU in 120 idle seconds, chat shown, input focused, process idle | ≤ 0.1 s |
| Main thread blocked while reading a 10 MB transcript | never more than 50 ms at a time |
| `claude` processes left 3 seconds after closing a window mid-turn | 0 |

The RAM of `claude` is reported next to these figures but not counted, as today.

## Testing

- `VibeDiffCore` tests decode every recorded line, encode every kind of line the app writes and compare them with the recordings, and run the process layer against a fake `claude`: a shell script that writes the recorded output of each step after each line it reads, records what it received, and exits with the recorded code.
- App tests drive the chat pane with the fake `claude` in a hidden test window, like the existing window tests.
- A test scans the fixtures for personal data (home folders other than `/Users/user`, e-mail addresses other than `noreply@anthropic.com` and `example.com`, keys, the machine's user and host name).
- Manual, by the user after logging in: one real conversation with an edit, a denied command, a question and a plan, in light and dark.

## Left to the builder

Exact colors, spacing and symbols; the shape of the custom layout fragment; how the frame clock is driven (`NSView.displayLink` or a `CADisplayLink` equivalent); how item ranges in the text storage are tracked; the wording of notes not quoted here; the order of lines inside an expanded tool line.

## Measured results

Version 1.1.0, release build, measured on 2026-12-19 on an 8-core Apple silicon Mac with a Retina display and macOS 27.3. The screen was locked and the display asleep the whole time, so windows counted as hidden, App Nap applied, no display link fired, and the terminal pane did not draw. Everything ran against the fake `claude`; no figure involves the real model.

How the figures were taken:

- **Test process.** `Tests/VibeDiffTests/ChatChecks.swift` (`VIBEDIFF_CHECK_CHAT=1`, `swift test -c release` with the Makefile's flags), three runs of the whole check and three of the history alone in a fresh process; ranges are given. A real project window of 1440 x 940 points, the chat 480 x 868 points, backing scale 2, the test runner's main thread at user-interactive priority as an app's is. In the middle, a 1,000-line TypeScript file with 100 changed lines. The fake streams the long conversation of the success criteria: 200 turns, each answer in 50 text deltas of 40 characters, then five tool calls with 8 KB results and the result line; one line every 10 ms (about 13 ms with the shell's own time). The test sends each turn's message when the previous turn has ended.
- **Frames.** With the display asleep no display link fires, and the chat falls back to its 0.1-second timer. The check calls the chat's frame method from a 60 Hz timer instead, then `displayIfNeeded` (layout, and drawing recorded into display lists) and `CATransaction.flush` (the layer commit, where the recorded drawing becomes pixels, on the main thread). A frame is timed when it had work.
- **Delta latency.** From the reader thread's timestamp of a text delta (`ClaudeConnection.onRead`) to the end of the frame that drew it.
- **Memory.** `footprint` of the test process, which also holds the test runner and the generated conversation's leftovers: 51 MB before its first window, where the app alone starts at 35 MB. History was loaded both in the same process after the streamed window was closed, and in a fresh process.
- **Real app.** `build/VibeDiff.app` started with `open -n -a … --args -ClaudePath <fake> -NSAppSleepDisabled YES` on an invented repository. The fake's answer to `initialize` is followed by all 200 turns, which the app shows as turns Claude Code started itself (no messages of the person, no scrolling).

| What | Figure | Target | Met | How |
|---|---|---|---|---|
| RAM with the long conversation streamed, after scrolling from top to bottom and opening 20 tool lines, the 1,000-line file open | 130 MB; 103–104 MB right after streaming; 127–128 MB with the terminal's shell started as well | ≤ 150 MB | yes | test process, `footprint` |
| The same after loading the conversation as history | 137–138 MB after loading and 149–150 MB after scrolling and opening 20 tool lines, in the same process after the first window was closed (112–113 MB then); in a fresh process 114–115 MB after loading and 148–150 MB after scrolling | ≤ 150 MB | yes, at the limit | test process, `footprint`; the test process starts at 51 MB, the app at 35 |
| RAM while the app shows the 200 turns as they stream, no scrolling | highest 97 MB, 94 MB at the end | ≤ 150 MB | yes | real app, `footprint` every 10 s |
| A streamed delta drawn by the next frame after it is read | 100.0% of 10,000 deltas | every delta | yes | test process, 60 Hz stand-in for the display link |
| The same in milliseconds, from the reader thread to the end of the frame that drew it | 95th percentile 20.6–20.8 ms over all 10,000 deltas, 20.1–21.3 ms over the last 1,000; median 13.7–13.8 ms; slowest 38.9–39.8 ms. Waiting for the next 60 Hz frame alone takes up to 16.7 ms | 95th percentile ≤ 16.7 ms, as worded in the success criteria | no | as above |
| Drawing per frame while streaming: the chat's frame work, layout, drawing, and the layer commit that rasterizes our drawing | 95th percentile 9.0 ms, slowest 23.2–24.7 ms; of it the frame work 2.4 ms, layout and recording the drawing 2.4 ms, the commit 5.1 ms (each at its own 95th percentile) | 95th percentile ≤ 8 ms | no | as above |
| Drawing per frame while scrolling the long conversation | 95th percentile 2.9–3.1 ms per 60-point step (scroll, layout, drawing and commit), slowest 7.5 ms; drawing the whole visible area again 4.5–4.7 ms | 95th percentile ≤ 8 ms | yes | test process, 3,608 steps after streaming and 2,942 through the history |
| CPU time in 120 quiet seconds, chat shown, `claude` idle | 0.00 s after the 200 turns | ≤ 0.1 s | yes | real app, `ps -o time` |
| Main thread blocked while reading the history, a 13.4 MB transcript | longest block 21–33 ms, layout of what is shown included; 166 of 200 turns shown, filled in 2.4–2.7 s | ≤ 50 ms | yes | test process, a thread that pings the main thread every millisecond |
| `claude` processes left 3 seconds after closing a window mid-turn | 0, in all runs | 0 | yes | test process, `pgrep` for the fake and for `claude` |

- **Found and fixed while measuring.** (1) The open last block of a streaming answer was put into the text again on every frame, so TextKit laid out and drew every line of a streaming code block again: 31 to 40 code lines drawn per frame at the 95th percentile. Now only the paragraphs that changed are replaced. (2) Every item put in at the end laid out the item above it again: text that ends with a line break gives its last paragraph an extra empty line, which moves to the new last paragraph. TextKit then kept the layout of everything shown while following the end (after 200 turns 115 MB of live heap, 57,621 `CTRun`s alone taking 26 MB; footprint 172 to 179 MB after scrolling), and the message bubble above a new answer was drawn twice. The text now always ends with a mark (a zero-width space and a line break) after the items, which cannot be selected or copied. The chat also drops the layout of text more than 15,000 characters from the visible area once the visible area has covered 60,000 characters, keeping the reader's line in place. (3) The bubbles and code backgrounds were translucent, so that the selection, which AppKit draws in a layer below the text, showed through. A translucent fill makes the layer commit rasterize the whole layer on the CPU: 52 to 55 ms for the frame that put in a 300-character message bubble and 37 to 40 ms for the next one, and 8 to 14 ms per frame while a paragraph with inline code grew. They are opaque now (the colors they had over the pane), and the chat draws the selection itself as a background of the text, above them. (4) The chat text view had automatic text replacement on, from the system's defaults: after a long conversation a background thread spent minutes at 100% of a core checking the whole text. Text checking is now off in the conversation (not in the input).
- **Not met: drawing per frame while streaming.** 9.0 ms at the 95th percentile, 1 ms over. The frames over 8 ms are those that draw the growing paragraph again: TextKit draws a paragraph as one layer, and the long conversation's answers have a 1,800-character paragraph, the worst case for this; each frame rasterizes up to about 486 x 140 points of text again. Answers with shorter paragraphs draw less per frame.
- **Not met as worded: a streamed delta within 16.7 ms.** Every delta was drawn by the first frame that started after it was read; the target in milliseconds cannot hold at 60 frames a second, as waiting for that frame alone takes up to 16.7 ms. On a 120 Hz display the wait halves.
- **At the limit: history after scrolling.** 148–150 MB. In a fresh process the heap then holds 46 MB of live objects while malloc keeps 115 MB of dirty pages; `malloc_zone_pressure_relief` gives almost nothing back, so it is fragmentation by short-lived layout and parsing objects, not free pages. The test process starts 16 MB above the app; the app's own figure after scrolling was not taken, as the app cannot be scrolled from outside.
- **Not measured.** The terminal's drawing (it does not draw on a locked screen; its shell was running in the "terminal started" figure), the display link itself, the real `claude` (about 150–170 MB of its own, from the protocol reference), and anything on a live display.

### Manual check with the real model

*Not done yet.* The user's Claude Code login had expired. To be done by the user after `claude auth login`: one real conversation with an edit, a denied command, a question and a plan, in light and dark; `claude`'s RSS after it (`ps -o rss= -p <pid>`); and whether streaming looks smooth on a live display. Results go here.
