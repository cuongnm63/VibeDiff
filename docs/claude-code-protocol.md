# Claude Code stream-json protocol, as observed

This is what VibeDiff relies on when it runs Claude Code in its chat pane: `claude -p` with JSON lines on stdin and stdout. Parts of it are undocumented, so every statement points to a recording.

Observed on Claude Code **2.1.352**. Claude Code changes often; treat anything marked *uncertain* as a guess, ignore unknown fields and message kinds, and record again when a new version behaves differently.

## How it was recorded

- The real `claude` binary was driven by a script, but its requests went to a **local stand-in for the Anthropic Messages API** (`ANTHROPIC_BASE_URL=http://127.0.0.1:<port>` with a dummy `ANTHROPIC_API_KEY`). The stand-in streams real Messages API events and chooses a scripted reply from a marker in the prompt (`[[WRITE]]`, `[[BASH]]`, `[[ASK]]`, `[[PLAN]]`, `[[SLOW]]`, `[[THINK]]`, `[[TASK]]`, `[[E500]]`, `[[TWO]]`).
- So everything between the host and the CLI is real: control requests, the permission flow, tool execution, transcripts, slash commands, signals. **Not** real: model text, thinking, token counts and costs, and anything specific to a subscription login such as rate-limit messages.
- Each run used a fresh `git init` folder, a separate `CLAUDE_CONFIG_DIR`, and an environment with only `HOME`, `PATH`, `TMPDIR` and `LANG`.
- The recorder lives in `Tests/Fixtures/ClaudeCode/recorder/` (Python 3, standard library only): `mock_api.py` is the stand-in, `driver.py` and `scenarios.py` run the scenarios, `make_fixtures.py` cleans the recordings, `show.py` prints one as a table. It needs no account.

### Evidence

Recordings are in `Tests/Fixtures/ClaudeCode/`. **"04 #18" means line 18 of `04_tool_permission_allowed.jsonl`**. Each line is

```json
{"t": 1.196, "dir": "in" | "out" | "err" | "note", "json": {...}}
```

or `"text"` instead of `"json"` for a line that is not JSON. `in` is what the host wrote to stdin, `out` the CLI's stdout, `err` its stderr, `note` the recorder's own remarks (arguments, waits, closing, exit code). `transcript_*.jsonl` are session files copied from the CLI's config folder. Paths are rewritten to `/Users/user/...`; large internal transcript entries (system prompt snapshots, skill listings) are replaced by `{"type": ..., "removed_by_fixture_tool": true}`.

| File | Scenario |
|---|---|
| 01 | two plain turns in one process |
| 02 | partial messages with thinking |
| 03 | `initialize` control request |
| 04, 05 | permission allowed; one allowed and one denied in the same message |
| 06, 07 | no permission host: denied; read-only command needs no permission |
| 08 | Allow Always with a suggestion |
| 09 | AskUserQuestion |
| 10 | plan mode and ExitPlanMode |
| 11, 12 | interrupt while streaming; interrupt and EOF with a permission pending |
| 13 | message sent while busy |
| 14 | `set_permission_mode`, `set_model`, unknown control request |
| 15 | slash commands |
| 16 | image input |
| 17 | background subagent |
| 18 | `--session-id`, `--resume`, `--continue`, missing session |
| 19, 20 | API error 500 with retries; not logged in |
| 21–24 | SIGINT busy, SIGTERM busy, EOF busy, SIGINT idle |
| 25 | folder never trusted, with project hooks |

## Command line

```
claude -p --input-format stream-json --output-format stream-json --verbose \
       --permission-prompt-tool stdio --include-partial-messages \
       [--session-id <new uuid> | --resume <session id> | --continue] \
       [--model <alias>] [--permission-mode <mode>]
```

| Flag | Needed | Observed |
|---|---|---|
| `-p --input-format stream-json --output-format stream-json` | yes | One process serves many turns (01 #3–#10). |
| `--verbose` | yes | Without it: `Error: When using --print, --output-format=stream-json requires --verbose`. |
| `--permission-prompt-tool stdio` | **yes, for permission questions** | Without it nothing is asked: calls that need approval are denied and reported as `system/permission_denied` (06 #8–#9), even after `initialize` (06 #2–#3). With it, `control_request` `can_use_tool` arrives (04 #18), and `AskUserQuestion` (plus `EnterPlanMode`/`ExitPlanMode` in plan mode) appear in `tools` (04 #3, compare 01 #4). The value is undocumented; it is what the Agent SDK passes. |
| `--include-partial-messages` | recommended | Adds `stream_event` lines (02, 04). Complete `assistant` messages still arrive. |
| `--replay-user-messages` | optional | Echoes each stdin user message with `uuid`, `timestamp`, `isReplay: true` (02 #5). |
| `--session-id <uuid>` | optional | Fixes the id of a new session (18 #3). An id already used fails: `Error: Session ID ... is already in use.` |
| `--resume <id>`, `--continue` | optional | See History. |
| `--permission-mode <mode>` | optional | Help lists `acceptEdits, auto, bypassPermissions, manual, dontAsk, plan`; `system/init` says `"permissionMode": "default"` when none is set (01 #4). |
| `--model <alias>` | optional | Resolved in `system/init` (`haiku` → `claude-haiku-5-5`). |
| `--forward-subagent-text` | optional | Subagent text arrives as `assistant` with `parent_tool_use_id` (17 #11). |
| `--include-hook-events` | optional | `system/hook_started`, `system/hook_response` (25 #4–#5). |

**Environment.** The child inherits whatever the host passes. When the host itself runs inside Claude Code, `CLAUDECODE` and `CLAUDE_CODE_*` are set and change the child's behavior; remove them.

## Lines on stdin

One JSON object per line.

- **User text**: `{"type":"user","message":{"role":"user","content":"Reply with the word ok"}}` (01 #3).
- **User text with an image**: `content` is an array of `{"type":"text","text":...}` and `{"type":"image","source":{"type":"base64","media_type":"image/png","data":"..."}}` (16 #2).
- **Control request**: `{"type":"control_request","request_id":"req_1","request":{"subtype":"...", ...}}`. The host chooses the id.
- **Control response** (answer to a CLI request): `{"type":"control_response","response":{"subtype":"success","request_id":"<the CLI's id>","response":{...}}}`.
- **A line that is not JSON ends the process at once**: stderr `Error parsing streaming input line ...`, exit within 0.1 s. Never write a partial line.
- A user message sent during a turn is queued and runs as the next turn, in order (13 #5, #7–#10).

## Lines on stdout

Every message has `session_id`; most have `uuid`. **Ignore unknown keys and unknown `type`/`subtype` values**: the binary knows many more than were seen.

| Kind | Evidence | Notes |
|---|---|---|
| `system` `init` | 01 #4, #8 | **At the start of every turn, not at process start**: nothing is printed until the first input (03). Fields used: `session_id, cwd, model, permissionMode, slash_commands, claude_code_version, tools`. After `/clear` it carries the new `session_id` (15 #52). |
| `system` `status` | 02 #4, 08 #8, 15 #40 | `status: "requesting"` before each API call, `"compacting"` during `/compact`; `status: null, permissionMode: "acceptEdits"` when the mode changes. |
| `stream_event` | 02 #6–#19 | `{"type":"stream_event","event":<Messages API event>,"parent_tool_use_id","api_message_id",...}`. Events: `message_start`, `content_block_start` (with `index` and the block type), `content_block_delta` (`text_delta`, `thinking_delta`, `signature_delta`, `input_json_delta`), `content_block_stop`, `message_delta`, `message_stop`. |
| `system` `thinking_tokens` | 02 #8 | `estimated_tokens`, `estimated_tokens_delta` while thinking streams. |
| `assistant` | 02 #11, #16 | **One line per content block**, all with the same `message.id`, sent when the block is complete and **before** its `content_block_stop` (02 #11 before #12). Content types: `text`, `thinking`, `tool_use`. An interrupted block has `"aborted": true` (11 #15). |
| `assistant` with `message.model: "<synthetic>"` | 15 #11, #17, #23; 19 #6; 20 #4 | Not from the model: output of local commands (`/cost`, `/context`, `/model`) and API errors. Errors add `error`, `is_api_error_message: true`, `api_error_status`, `api_error`. |
| `user` with `tool_result` | 04 #20, 05 #17 | `message.content[]` of `{tool_use_id, content, is_error}`, plus `tool_use_result` (Write: `{type: "create", filePath, content, structuredPatch, originalFile}`) and `tool_result_meta[]`; an entry with `non_execution_kind` (`permission-rule`, `user-rejected`) means the call never ran (05 #17, 06 #9, 12 #23, #38). `content` can be a string or an array of text blocks (17 #7). |
| `user` with text | 11 #19, 12 #25, 14 #10, 15 #44–#45 | Not the user's own words: `[Request interrupted by user]`, `[Request interrupted by user for tool use]`, `<local-command-stdout>...</local-command-stdout>`, the summary after `/compact`. Show as notes. |
| `control_request` `can_use_tool` | 04 #18 | See Permissions. |
| `control_cancel_request` | 12 #21 | `{"type":"control_cancel_request","request_id":"<pending can_use_tool id>"}` when the turn is interrupted. Remove the question. |
| `control_response` | 03 #3, 14 #7 | Answer to a host request; `subtype: "success"` or `"error"`. |
| `system` `permission_denied` | 06 #8 | `tool_name, tool_use_id, message`. Seen when no permission host exists. |
| `system` `api_retry` | 19 #4–#5 | `attempt, max_retries, retry_delay_ms, error_status, error`. |
| `system` `informational` | 10 #12 | `tag, content, level`. A notice for the user. |
| `system` `compact_boundary` | 15 #43 | Followed by a `user` message holding the summary (15 #44). |
| `conversation_reset` | 15 #50 | After `/clear`: `new_conversation_id`. Later lines use the new id. |
| `system` `background_tasks_changed`, `task_started`, `task_updated`, `task_notification` | 17 #5, #6, #12, #13 | Background subagents. |
| `result` | 01 #6 | End of every turn: `subtype` (`success`, `error_during_execution`), `is_error`, `result` (final text), `terminal_reason` (`completed`, `aborted_streaming`, `api_error`), `duration_ms`, `total_cost_usd` (running total for the session), `usage`, `errors[]`, `startup_failure_reason`. **API errors come as `subtype: "success"` with `is_error: true`** (19 #7, 20 #5); interrupts as `error_during_execution` (11 #20). |

Declared by the binary but not seen: lifecycle and session-state messages, prompt suggestions, rate-limit events (*uncertain*; may appear with a subscription login).

## Permissions

### The question

Requires `--permission-prompt-tool stdio`. CLI → host (04 #18):

```json
{"type":"control_request","request_id":"8455f9b9-...","request":{"subtype":"can_use_tool","tool_name":"Write",
 "display_name":"Write","input":{"file_path":"/abs/path/a.txt","content":"hi\n"},"description":"a.txt",
 "permission_suggestions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}],"tool_use_id":"toolu_..."}}
```

- A command outside the project (05 #15) adds `blocked_path` and the suggestions `addRules` (`{"toolName":"Bash","ruleContent":"..."}`, `behavior: "allow"`, `destination: "localSettings"`), `addDirectories` (`destination: "session"`) and `setMode acceptEdits`.
- `input` paths are already absolute, although the model sent `a.txt`.
- The question can arrive while the message is still streaming (10 #21 comes before #22, `content_block_stop`).
- Two tool calls in one message are asked one after the other; the second only after the first was answered and ran (05 #12–#17).
- Read-only commands such as `ls`, and the plan file in plan mode, need no permission (07 #4–#5, 10 #9).
- In a folder never trusted in an interactive session, `permissions.allow` from the project's `.claude/settings.json` is ignored with a warning on stderr (25 #3), so the host is asked (25 #9).

### Answers

- **Allow**: `{"behavior":"allow","updatedInput":{...}}` inside the control response (04 #19). `updatedInput` is the input to run; send it back unchanged unless the user edited it.
- **Deny**: `{"behavior":"deny","message":"..."}`. The tool result becomes `is_error: true` with that message and the turn continues; the model reads the message (05 #16–#17).
- **Allow always**: allow plus `"updatedPermissions": [<entries from permission_suggestions>]` (08 #7). With `setMode acceptEdits` for the session, the CLI reports `system/status permissionMode: acceptEdits` (08 #8); the next Write runs without a question (08 #16) while Bash still asks (08 #17). A `localSettings` destination writes `.claude/settings.local.json` in the project (documented; not recorded, to avoid writing rules).

### AskUserQuestion

Arrives as `can_use_tool` with `tool_name: "AskUserQuestion"`, `requires_user_interaction: true` and `input.questions[]` of `{question, header, options[{label, description}], multiSelect}` (09 #5). Answer with allow, the questions unchanged, and `answers` keyed by question text (09 #6):

```json
{"behavior":"allow","updatedInput":{"questions":[...],"answers":{"Which color?":"Blue"}}}
```

The tool result reads `Your questions have been answered: "Which color?"="Blue". ...` (09 #7). Documented but not recorded: several choices as an array or joined with `", "`, free text as the value. The tool exists only with a permission host.

### Plan approval

In plan mode the model writes its plan to `<config>/plans/<name>.md` without asking (10 #9), then calls `ExitPlanMode`, which arrives as `can_use_tool` with `input: {"plan": "<text>", "planFilePath": "..."}` and `requires_user_interaction: true` (10 #21). Approve with allow plus `updatedPermissions: [{"type":"setMode","mode":"acceptEdits" or "default","destination":"session"}]` to leave plan mode (10 #23, status #26, result text "User has approved your plan..." #27). Deny with a message to keep planning.

*Uncertain*: in plan mode the requests used a different model than `--model` asked for (10 #9 compared with #33).

## Host requests

All answered with `control_response` carrying the same `request_id`.

| `subtype` | Request | Response | Evidence |
|---|---|---|---|
| `initialize` | `{}` | `commands[] {name, description, argumentHint, aliases}`, `models[] {value, resolvedModel, displayName, description}`, `account {tokenSource, apiKeySource, apiProvider}`, `current_permission_mode`, `pid`, `session_state` | 03 #2–#3 |
| `interrupt` | `{}` | `{"still_queued": []}`, then an `assistant` line with `aborted: true`, `[Request interrupted by user]`, and `result` `error_during_execution` with `terminal_reason: "aborted_streaming"` | 11 #13–#20 |
| `set_permission_mode` | `{"mode":"acceptEdits"}` | `{"mode":"acceptEdits"}` and `system/status` | 14 #6–#9 |
| `set_model` | `{"model":"sonnet"}` | `{"model":"claude-sonnet-5-5"}` and a `<local-command-stdout>Set model to ...` user line | 14 #8–#11 |
| `get_context_usage` | `{}` | `categories[] {id, name, tokens}` | 12 #8–#9 |
| `mcp_status` | `{}` | `{"mcpServers": []}` | 12 #10–#11 |
| anything else | | `{"subtype":"error","error":"Unsupported control request subtype: ...","error_code":"unsupported_request"}` | 14 #12–#13 |

The `initialize` response carries no session id. Names seen in the binary but not tried: `set_max_thinking_tokens`, `stop_task`, `rewind_files`, `reload_plugins`, `rename_session`. Check for the unsupported-request error before relying on any of them.

**Interrupt with a question pending** (12): the CLI sends `control_cancel_request` for the pending id (#21), both tool calls get a rejected result (#23–#24), `[Request interrupted by user for tool use]` (#25), then `result` (#26). A user message queued during the wait still runs afterwards as its own turn (#27–#29), although the response said `still_queued: []`.

## Slash commands

Sent as ordinary user text (15).

| Text | What happens | Lines |
|---|---|---|
| `/cost` | No API call. Synthetic assistant text with a cost table; `result` with `num_turns: 0`. | #9–#12 |
| `/context` | Synthetic assistant text with a markdown table. | #15–#18 |
| `/model sonnet` | Synthetic text `Set model to ...`; later turns use it; `system/init` shows it next turn. | #21–#24, #29 |
| `/hello` (a project skill) | The skill text goes to the model as the prompt; a normal turn. | #27–#30 |
| `/nosuchcommand` | Goes to the model with a note that no such command exists; a normal turn. | #33–#36 |
| `/compact` | `status: "compacting"`, `compact_boundary`, a `user` summary, `<local-command-stdout>Compacted </local-command-stdout>`, `result`. | #39–#46 |
| `/clear` | `conversation_reset` with a new id, `background_tasks_changed`, `system/init` with the **new** `session_id`, `result`. | #49–#53 |

Terminal-only commands such as `/login` are not available in `-p` (documented; not tried).

## History

- A new process with `--resume <id>` continues the conversation: the API request contained the earlier turns. `--continue` picks the most recent session of the folder (18 #20).
- **Resuming prints no history**: nothing arrived in 4 s before the first new message (18 #8–#9). A host that shows earlier messages must read the transcript file.
- An unknown id gives stderr `No conversation found with session ID: ...` and a `result` with `is_error: true`, `errors: ["No conversation found ..."]` and `startup_failure_reason: "resume_target_not_found"`, then the process ends (18 #26–#27).
- **Transcript file**: `<config>/projects/<folder name>/<session id>.jsonl`, where `<config>` is `CLAUDE_CONFIG_DIR` or `~/.claude`, and `<folder name>` is the working folder's absolute path with **every character other than A–Z, a–z and 0–9 replaced by `-`** (a space, `_`, `.` and each Vietnamese letter all become `-`). A name longer than 200 characters is cut to 200 and gets `-` and a short hash appended, which a host cannot compute; match the prefix and check the `cwd` inside the file instead. (Checked with paths containing spaces, `_`, `.`, Vietnamese letters, and a 300-character path.)
- **Transcript lines** are mixed. Conversation entries have `type: "user"` or `"assistant"`, `uuid`, `parentUuid`, `isSidechain`, `message` (the same shape as on stdout), `timestamp`, `cwd`, `toolUseResult`. Others are internal (`queue-operation`, `attachment`, `api-request*`, `last-prompt`, `cost-state`, `mode`, ...). One assistant message is split into one entry per content block (`transcript_tool_allowed.jsonl` lines 21–22). To rebuild what was shown, follow `parentUuid` back from the leaf (`leafUuid` of the last `last-prompt` entry) and keep `user` and `assistant` entries that are not `isSidechain` and not `isMeta`.
- A transcript of three tiny turns was 174 KB, mostly prompt snapshots; read it off the main thread. The format is internal and may change.

## Login and trust

- **Not logged in** (no credentials at all): the turn produces synthetic assistant text `Not logged in · Please run /login` with `error: "authentication_failed"` and `api_error: "no_credential"`; the `result` has `is_error: true`, `subtype: "success"`, `terminal_reason: "api_error"`; exit code 1 after EOF (20 #4, #5, #8). There is no login over the protocol; the user must run `claude auth login` (or `/login` in an interactive session).
- **Expired login**: seen once outside the recordings, as `result` text `Failed to authenticate: OAuth session expired and could not be refreshed`.
- **Trust**: `-p` never shows the trust dialog. In a folder never trusted, the project's `permissions.allow` is ignored (25 #3) but **project hooks run**: a `SessionStart` hook created a file (25 #4–#5, #14), as the documentation warns for `.claude/settings.json` hooks and `.mcp.json` servers.

## Process behavior

| Event | Behavior | Evidence |
|---|---|---|
| Many turns | One process; `system/init` and `result` per turn; idle between turns indefinitely. | 01, 15 |
| Message during a turn | Queued; runs after the current `result`. | 13 |
| `result` without a new message | After a background task finishes, the CLI runs a turn by itself. | 17 #15–#17 |
| EOF while idle | Exits 0 after about 0.9 s; exit 1 if the last turn was an API error. | 01 #12, 19 #15, 20 #8 |
| EOF during a turn | Finishes the turn, prints `result`, exits 0. | 23 #5–#8 |
| EOF with a question pending | The pending call fails (`Tool permission stream closed before response received`), the turn ends, exit 0. | 12 #37–#41 |
| EOF with a background subagent | Waits for it and runs one more turn before exiting (documented: up to 10 minutes). | 17 #10–#18 |
| SIGINT during a turn | The same lines as an interrupt, then **the process exits 0**. Use the `interrupt` request instead. | 21 #5–#9 |
| SIGINT while idle | Exits 0. | 24 |
| SIGTERM during a turn | Exits 143 with **no `result`**; the partial reply is lost. | 22 #5–#6 |
| Line on stdin that is not JSON | Exits at once. | — |
| Memory | About 150 MB RSS after one turn, 172 MB after nine turns including `/compact`. | 02 #21, 15 #61 |
| Start | First output 0.7–1.3 s after the first input. | all |

The process also opens a Unix socket (`messaging_socket_path` in `system/init`) for injecting messages.

## Differences from the documentation

- Documentation: a permission host is an Agent SDK app with `canUseTool`, or an MCP tool passed with `--permission-prompt-tool`. Binary: a plain stream-json host gets `can_use_tool` only with the undocumented `--permission-prompt-tool stdio` (06, 07).
- Documentation: `-p` starts in "manual" mode when nothing sets one. Binary: `system/init` says `default` (*uncertain* whether these are one mode under two names).
- Documentation: `system/init` is the first event. Binary: it is the first of each turn, and nothing is printed before the first input (03); `initialize` is answered before any `system/init`.
- Confirmed as documented: API errors as `subtype: "success"` with `is_error: true` (19, 20); SIGTERM gives 143 and no result (22); AskUserQuestion answers keyed by question text (09); hooks of untrusted projects run in `-p` (25). Not documented: SIGINT also ends the process (21).

## What a client must handle

1. **Start** with the command line above in the project folder, without `CLAUDECODE` and `CLAUDE_CODE_*`. Send `initialize` first for the command list, models and current mode. Expect no `system/init` before the first message.
2. **Framing**: read stdout as UTF-8 lines of any length; decode each on its own; skip unknown kinds and fields; keep stderr separately. Write whole lines only, from one queue, produced by a JSON encoder.
3. **Turns**: busy from sending a message until its `result`; queued messages each get their own `result`; a `result` can also arrive unasked (17). `status: "requesting"` means waiting for the API; `api_retry` means retrying.
4. **Streaming**: build the live text from `stream_event` deltas keyed by `api_message_id` and `index`; replace it with the `assistant` block of the same message when it arrives. Thinking comes the same way.
5. **Tool calls**: a `tool_use` block opens a call; the `tool_result` with the same `tool_use_id` closes it, with `is_error` for failure and `tool_use_result` for details. Lines with `parent_tool_use_id` belong to a subagent.
6. **Permission questions**: answer every `can_use_tool` with allow (input back), allow with `updatedPermissions`, or deny with a message. Drop the question on `control_cancel_request`. Several can come one after another in one turn.
7. **AskUserQuestion** and **ExitPlanMode** are permission questions with their own answers (above).
8. **Stop** with the `interrupt` request, never SIGINT.
9. **Mode and model** with `set_permission_mode` and `set_model`; follow `system/status` and the next `system/init` for changes made by typed commands.
10. **Synthetic messages** (`model: "<synthetic>"`, `[Request interrupted ...]`, `<local-command-stdout>`) are notes, not chat messages; `is_api_error_message` is an error.
11. **Results**: decide on `is_error`, not on `subtype`. `total_cost_usd` is a running total.
12. **`/clear`** changes the session id (`conversation_reset`); remember the new one for resuming.
13. **History** comes only from the transcript file.
14. **Login** cannot be done over the protocol; recognize `authentication_failed` and send the user to `claude auth login`.
15. **Ending**: interrupt, close stdin, and signal only after a grace period; expect the process to linger while background agents finish.
