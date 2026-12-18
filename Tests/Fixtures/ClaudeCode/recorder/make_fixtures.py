"""Copy recordings to fixtures/ with personal and machine-specific values replaced.

Usage: python3 -I make_fixtures.py [--in-place FOLDER]
--in-place cleans the .jsonl files of FOLDER where they are; every file keeps its lines in order.
"""
import glob, json, os, re, sys, tempfile

ROOT = os.environ.get("RECORDER_WORK") or os.path.join(tempfile.gettempdir(), "vibediff-recorder")
SPIKE = ROOT
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+")
KEEP_EMAILS = {"noreply@anthropic.com"}
HOME = os.path.expanduser("~")
MAP = {
    "plain_text": "01_plain_text", "partial": "02_partial_messages_thinking", "initialize": "03_initialize_control_request",
    "tool_allowed": "04_tool_permission_allowed", "tool_denied": "05_tool_permission_denied",
    "init_handler": "06_no_permission_handler_auto_denied", "tool_nohandler": "07_readonly_bash_needs_no_permission",
    "perm_always": "08_permission_allow_always", "ask": "09_ask_user_question", "plan": "10_plan_mode_exit_plan",
    "interrupt": "11_interrupt_streaming_turn", "perm_pending": "12_permission_pending_interrupt_and_eof",
    "queue_two": "13_queued_user_messages", "set_mode_model": "14_set_permission_mode_set_model",
    "slash": "15_slash_commands", "image": "16_image_input", "subagent": "17_background_subagent",
    "resume": "18_resume_continue_missing", "error_500": "19_error_api_500_retries", "error_auth": "20_error_not_logged_in",
    "sig_int_busy": "21_sigint_during_turn", "sig_term_busy": "22_sigterm_during_turn", "sig_eof_busy": "23_stdin_eof_during_turn",
    "sig_int_idle": "24_sigint_when_idle", "trust": "25_untrusted_folder_project_hooks",
}


def redact(text):
    text = text.replace(SPIKE + "/ws/", "/Users/user/projects/")
    text = text.replace(SPIKE + "/cfg/", "/Users/user/.claude-config/")
    text = text.replace(SPIKE, "/Users/user/chat-spike")
    text = re.sub(r"-private-tmp-claude-501-s-\d+-scratchpad-chat-spike-ws-", "-Users-user-projects-", text)
    text = re.sub(r"/private/tmp/claude-\d+/", "/private/tmp/claude-user/", text)
    text = text.replace(HOME, "/Users/user")
    text = emails(text)
    text = re.sub(r"Git user: [^\\\n]*", "Git user: user", text)
    text = text.replace(os.path.basename(HOME), "user")
    return text


TRANSCRIPT_DROP = {"api-request-shape", "api-request-blob"}
ATTACH_STUB = {"prompt_snapshot", "skill_listing", "agent_listing_delta", "deferred_tools_delta", "environment", "session_context"}


def emails(text):
    return EMAIL.sub(lambda m: m.group(0) if m.group(0) in KEEP_EMAILS else "user@example.com", text)


def transcript(src, dst, clean=redact):
    out = []
    for line in open(src):
        j = json.loads(line)
        if j.get("type") in TRANSCRIPT_DROP:
            out.append(json.dumps({"type": j["type"], "removed_by_fixture_tool": True}))
            continue
        if j.get("type") == "attachment":
            j.pop("rendered", None)
        att = j.get("attachment")
        if isinstance(att, dict):
            att.pop("rendered", None)
        if isinstance(att, dict) and att.get("type") in ATTACH_STUB:
            j["attachment"] = {"type": att["type"], "removed_by_fixture_tool": True}
        out.append(json.dumps(j))
    open(dst, "w").write(clean("\n".join(out) + "\n"))


def clean_in_place(folder):
    for path in sorted(glob.glob(os.path.join(folder, "*.jsonl"))):
        if os.path.basename(path).startswith("transcript_"):
            transcript(path, path, emails)
        else:
            text = open(path).read()
            open(path, "w").write(emails(text))


if len(sys.argv) == 3 and sys.argv[1] == "--in-place":
    clean_in_place(sys.argv[2])
    print("ok")
    sys.exit(0)

os.makedirs(os.path.join(ROOT, "fixtures"), exist_ok=True)
for name, fx in MAP.items():
    src = os.path.join(ROOT, "runs", name + ".jsonl")
    open(os.path.join(ROOT, "fixtures", fx + ".jsonl"), "w").write(redact(open(src).read()))
for name, fx in [("resume", "transcript_resume_three_turns"), ("tool_allowed", "transcript_tool_allowed")]:
    src = glob.glob(os.path.join(ROOT, "cfg", name, "projects", "*", "*.jsonl"))
    src = [s for s in src if "11111111" in s] if name == "resume" else src
    transcript(src[0], os.path.join(ROOT, "fixtures", fx + ".jsonl"))
print("ok")
