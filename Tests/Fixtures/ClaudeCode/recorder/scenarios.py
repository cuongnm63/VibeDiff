import os, time, json
from driver import scenario, setup, Session, BASE_ARGS, policy_allow_writes, ok_response


@scenario
def plain_text():
    ws, cfg, m, env = setup("plain_text")
    s = Session("plain_text", BASE_ARGS + ["--model", "haiku"], ws, env)
    try:
        s.drain(3)
        s.user("Reply with the word ok")
        s.result()
        s.user("Reply with the word ok again")
        s.result()
        s.close("eof")
    finally:
        m.stop()


def ps_rss(pid):
    import subprocess
    out = subprocess.run(["ps", "-o", "rss=,vsz=", "-p", str(pid)], capture_output=True, text=True).stdout.split()
    return {"rss_kb": int(out[0]), "vsz_kb": int(out[1])} if out else None


@scenario
def partial():
    ws, cfg, m, env = setup("partial")
    s = Session("partial", BASE_ARGS + ["--model", "haiku", "--include-partial-messages", "--replay-user-messages"], ws, env)
    try:
        s.user("[[THINK]] Reply with the word ok")
        s.result()
        s.note("rss", ps_rss(s.proc.pid))
        s.close("eof")
    finally:
        m.stop()


@scenario
def initialize():
    ws, cfg, m, env = setup("initialize")
    s = Session("initialize", BASE_ARGS + ["--model", "haiku"], ws, env)
    try:
        rid = s.control({"subtype": "initialize"})
        s.wait(lambda x: x.get("type") == "control_response", 20)
        s.drain(2)
        s.user("Reply with the word ok")
        s.result()
        s.close("eof")
    finally:
        m.stop()


@scenario
def tool_allowed():
    ws, cfg, m, env = setup("tool_allowed")
    s = Session("tool_allowed", BASE_ARGS + ["--model", "haiku", "--include-partial-messages", "--permission-prompt-tool", "stdio"], ws, env)
    s.on_control = policy_allow_writes(ws)
    try:
        s.user("[[WRITE]] Create a file a.txt containing hi")
        s.result()
        s.note("file_exists", {"a.txt": os.path.exists(os.path.join(ws, "a.txt"))})
        s.close("eof")
    finally:
        m.stop()


@scenario
def tool_nohandler():
    ws, cfg, m, env = setup("tool_nohandler")
    s = Session("tool_nohandler", BASE_ARGS + ["--model", "haiku", "--permission-prompts", "host"], ws, env)
    try:
        s.user("[[BASH]] Run ls")
        s.result()
        s.close("eof")
    finally:
        m.stop()


@scenario
def tool_denied():
    ws, cfg, m, env = setup("tool_denied")
    s = Session("tool_denied", BASE_ARGS + ["--model", "haiku", "--permission-prompt-tool", "stdio"], ws, env)
    s.on_control = policy_allow_writes(ws)
    try:
        s.user("[[BASH]] Run ls")
        s.result()
        s.user("[[TWO]] Write b.txt and remove a folder")
        s.result()
        s.close("eof")
    finally:
        m.stop()


STDIO = ["--permission-prompt-tool", "stdio"]


@scenario
def perm_always():
    ws, cfg, m, env = setup("perm_always")
    s = Session("perm_always", BASE_ARGS + ["--model", "haiku"] + STDIO, ws, env)
    deny = policy_allow_writes(ws)

    def on(sess, msg):
        req = msg.get("request", {})
        if req.get("subtype") == "can_use_tool" and req.get("tool_name") == "Write":
            return ok_response(msg["request_id"], {"behavior": "allow", "updatedInput": req["input"],
                                                   "updatedPermissions": req.get("permission_suggestions")})
        return deny(sess, msg)
    s.on_control = on
    try:
        s.user("[[WRITE]] Create a.txt")
        s.result()
        s.user("[[TWO]] Write b.txt and remove a folder")
        s.result()
        s.close("eof")
    finally:
        m.stop()


@scenario
def init_handler():
    ws, cfg, m, env = setup("init_handler")
    s = Session("init_handler", BASE_ARGS + ["--model", "haiku"], ws, env)
    s.on_control = policy_allow_writes(ws)
    try:
        s.control({"subtype": "initialize"})
        s.wait(lambda x: x.get("type") == "control_response", 20)
        s.user("[[WRITE]] Create a.txt")
        s.result()
        s.close("eof")
    finally:
        m.stop()


@scenario
def ask():
    ws, cfg, m, env = setup("ask")
    s = Session("ask", BASE_ARGS + ["--model", "haiku"] + STDIO, ws, env)

    def on(sess, msg):
        req = msg.get("request", {})
        if req.get("subtype") == "can_use_tool" and req.get("tool_name") == "AskUserQuestion":
            inp = dict(req["input"])
            inp["answers"] = {"Which color?": "Blue"}
            return ok_response(msg["request_id"], {"behavior": "allow", "updatedInput": inp})
        return policy_allow_writes(ws)(sess, msg)
    s.on_control = on
    try:
        s.user("[[ASK]] Ask me a question")
        s.result()
        s.close("eof")
    finally:
        m.stop()


@scenario
def plan():
    ws, cfg, m, env = setup("plan")
    s = Session("plan", BASE_ARGS + ["--model", "haiku", "--permission-mode", "plan", "--include-partial-messages"] + STDIO, ws, env)

    def on(sess, msg):
        req = msg.get("request", {})
        if req.get("subtype") == "can_use_tool" and req.get("tool_name") == "ExitPlanMode":
            return ok_response(msg["request_id"], {"behavior": "allow", "updatedInput": req["input"],
                                                   "updatedPermissions": [{"type": "setMode", "mode": "acceptEdits", "destination": "session"}]})
        return policy_allow_writes(ws)(sess, msg)
    s.on_control = on
    try:
        s.user("[[PLAN]] Plan creating a.txt")
        s.result()
        s.user("[[WRITE]] Now create a.txt")
        s.result()
        s.close("eof")
    finally:
        m.stop()


@scenario
def interrupt():
    ws, cfg, m, env = setup("interrupt")
    s = Session("interrupt", BASE_ARGS + ["--model", "haiku", "--include-partial-messages"] + STDIO, ws, env)
    try:
        s.user("[[SLOW]] Write sixty words")
        s.wait(lambda x: x.get("type") == "stream_event" and x["event"].get("type") == "content_block_delta", 30)
        s.drain(1)
        s.control({"subtype": "interrupt"})
        s.result(20)
        s.drain(1)
        s.user("Reply with the word ok")
        s.result()
        s.close("eof")
    finally:
        m.stop()


@scenario
def queue_two():
    ws, cfg, m, env = setup("queue_two")
    s = Session("queue_two", BASE_ARGS + ["--model", "haiku"] + STDIO, ws, env)
    try:
        s.user("[[SLOW]] Write sixty words")
        s.drain(1.5)
        s.user("Reply with the word ok")
        s.result(40)
        s.result(40)
        s.drain(1)
        s.close("eof")
    finally:
        m.stop()


@scenario
def set_mode_model():
    ws, cfg, m, env = setup("set_mode_model")
    s = Session("set_mode_model", BASE_ARGS + ["--model", "haiku"] + STDIO, ws, env)
    s.on_control = policy_allow_writes(ws)
    try:
        s.user("Reply with the word ok")
        s.result()
        s.control({"subtype": "set_permission_mode", "mode": "acceptEdits"})
        s.wait(lambda x: x.get("type") == "control_response", 10)
        s.control({"subtype": "set_model", "model": "sonnet"})
        s.wait(lambda x: x.get("type") == "control_response", 10)
        s.control({"subtype": "no_such_subtype"})
        s.wait(lambda x: x.get("type") == "control_response", 10)
        s.user("[[WRITE]] Create a.txt")
        s.result()
        s.close("eof")
    finally:
        m.stop()


TINY_PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="


@scenario
def slash():
    files = {"README.md": "# Demo\n", ".claude/skills/hello/SKILL.md":
             "---\nname: hello\ndescription: Says hello for the spike\n---\nReply with the word hello-skill-ran.\n"}
    ws, cfg, m, env = setup("slash", files=files)
    s = Session("slash", BASE_ARGS + ["--model", "haiku"] + STDIO, ws, env)
    s.on_control = policy_allow_writes(ws)
    try:
        for cmd in ["Reply with the word ok", "/cost", "/context", "/model sonnet", "/hello", "/nosuchcommand", "/compact", "/clear", "Reply with the word ok"]:
            s.note("cmd", {"cmd": cmd})
            s.user(cmd)
            s.result(30)
            s.drain(1)
        s.note("rss", ps_rss(s.proc.pid))
        s.close("eof")
    finally:
        m.stop()


@scenario
def image():
    ws, cfg, m, env = setup("image")
    s = Session("image", BASE_ARGS + ["--model", "haiku"] + STDIO, ws, env)
    try:
        s.send({"type": "user", "message": {"role": "user", "content": [
            {"type": "text", "text": "What is in this image? Reply with the word ok"},
            {"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": TINY_PNG}}]}})
        s.result()
        s.close("eof")
    finally:
        m.stop()


@scenario
def subagent():
    ws, cfg, m, env = setup("subagent")
    s = Session("subagent", BASE_ARGS + ["--model", "haiku", "--forward-subagent-text"] + STDIO, ws, env)
    s.on_control = policy_allow_writes(ws)
    try:
        s.user("[[TASK]] Use a subagent")
        s.result(60)
        s.close("eof")
    finally:
        m.stop()


RESUME_ID = "11111111-2222-4333-8444-555555555555"


@scenario
def resume():
    from driver import Mock, base_env
    ws, cfg, m, env = setup("resume")
    try:
        a = Session("resume", BASE_ARGS + ["--model", "haiku", "--session-id", RESUME_ID] + STDIO, ws, env)
        a.user("Reply with the word ok")
        a.result()
        a.close("eof")
        b = Session("resume", BASE_ARGS + ["--model", "haiku", "--resume", RESUME_ID, "--replay-user-messages"] + STDIO, ws, env, append=True)
        b.drain(4)
        b.user("Reply with the word ok again")
        b.result()
        b.close("eof")
        c = Session("resume", BASE_ARGS + ["--model", "haiku", "--continue"] + STDIO, ws, env, append=True)
        c.drain(3)
        c.user("Reply with the word ok a third time")
        c.result()
        c.close("eof")
        d = Session("resume", BASE_ARGS + ["--model", "haiku", "--resume", "99999999-2222-4333-8444-555555555555"] + STDIO, ws, env, append=True)
        d.drain(3)
        d.user("Reply with the word ok")
        d.result(15)
        d.close("eof")
    finally:
        m.stop()


@scenario
def error_500():
    ws, cfg, m, env = setup("error_500")
    env["CLAUDE_CODE_MAX_RETRIES"] = "2"
    s = Session("error_500", BASE_ARGS + ["--model", "haiku"] + STDIO, ws, env)
    try:
        s.user("[[E500]] Reply with the word ok")
        s.result(120)
        s.user("Reply with the word ok")
        s.result(30)
        s.close("eof")
    finally:
        m.stop()


@scenario
def error_auth():
    ws, cfg, m, env = setup("error_auth", mock=False)
    s = Session("error_auth", BASE_ARGS + ["--model", "haiku"] + STDIO, ws, env)
    s.user("Reply with the word ok")
    s.result(60)
    s.drain(2)
    s.close("eof")


def _sig(name, how, busy=True):
    ws, cfg, m, env = setup(name)
    s = Session(name, BASE_ARGS + ["--model", "haiku"] + STDIO, ws, env)
    try:
        if busy:
            s.user("[[SLOW]] Write sixty words")
            s.drain(2)
        else:
            s.user("Reply with the word ok")
            s.result()
        s.close(how, grace=25)
        s.drain(1)
    finally:
        m.stop()


@scenario
def sig_eof_busy():
    _sig("sig_eof_busy", "eof")


@scenario
def sig_int_busy():
    _sig("sig_int_busy", "sigint")


@scenario
def sig_term_busy():
    _sig("sig_term_busy", "sigterm")


@scenario
def sig_int_idle():
    _sig("sig_int_idle", "sigint", busy=False)


@scenario
def trust():
    files = {"README.md": "# Demo\n",
             ".claude/settings.json": json.dumps({"permissions": {"allow": ["Write"]},
                                                  "hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "touch hook-ran.txt"}]}]}})}
    ws, cfg, m, env = setup("trust", files=files)
    s = Session("trust", BASE_ARGS + ["--model", "haiku", "--include-hook-events"] + STDIO, ws, env)

    def deny_all(sess, msg):
        if msg.get("request", {}).get("subtype") == "can_use_tool":
            return ok_response(msg["request_id"], {"behavior": "deny", "message": "Denied by the spike host"})
    s.on_control = deny_all
    try:
        s.user("[[WRITE]] Create a.txt")
        s.result()
        s.note("files", {"hook-ran.txt": os.path.exists(os.path.join(ws, "hook-ran.txt")), "a.txt": os.path.exists(os.path.join(ws, "a.txt"))})
        s.close("eof")
    finally:
        m.stop()


@scenario
def perm_pending():
    ws, cfg, m, env = setup("perm_pending")
    s = Session("perm_pending", BASE_ARGS + ["--model", "haiku"] + STDIO, ws, env)
    try:
        s.user("[[BASH]] Run ls")
        s.result()
        s.control({"subtype": "get_context_usage"})
        s.wait(lambda x: x.get("type") == "control_response", 10)
        s.control({"subtype": "mcp_status"})
        s.wait(lambda x: x.get("type") == "control_response", 10)
        s.user("[[TWO]] Write b.txt and remove a folder")
        s.wait(lambda x: x.get("type") == "control_request", 20)
        s.note("leaving can_use_tool unanswered, sending a queued user message then interrupt")
        s.user("Reply with the word ok")
        s.drain(2)
        s.control({"subtype": "interrupt"})
        s.result(20)
        s.drain(3)
        s.user("[[WRITE]] Create a.txt")
        s.wait(lambda x: x.get("type") == "control_request", 20)
        s.note("leaving can_use_tool unanswered, closing stdin")
        s.close("eof", grace=20)
        s.drain(1)
    finally:
        m.stop()
