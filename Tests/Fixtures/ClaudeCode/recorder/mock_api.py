"""Scripted stand-in for the Anthropic Messages API, so the real claude binary can be driven without a login.

The reply is chosen from a marker in the last user text of a main-loop request:
  [[WRITE]] -> tool_use Write a.txt      [[BASH]] -> tool_use Bash "ls"
  [[ASK]]   -> tool_use AskUserQuestion  [[PLAN]] -> tool_use ExitPlanMode
  [[SLOW]]  -> slow text stream          [[THINK]] -> thinking block + text
  [[E500]]  -> HTTP 500                  [[TWO]] -> Write then Bash in one message
  [[TASK]]  -> tool_use Task (subagent)
After a tool_result the reply is plain text "Done.".
Usage: python3 -I mock_api.py PORT LOGFILE
"""
import json, sys, time, uuid, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1])
LOG = open(sys.argv[2], "a", buffering=1)
lock = threading.Lock()


def log(obj):
    with lock:
        LOG.write(json.dumps(obj) + "\n")


def last_user_text(body):
    """Text and tool_result presence across the trailing run of user messages."""
    texts, has_result = [], False
    for msg in reversed(body.get("messages") or []):
        if msg.get("role") == "assistant":
            break
        content = msg.get("content")
        if isinstance(content, str):
            texts.insert(0, content)
            continue
        for b in content or []:
            if b.get("type") == "text":
                texts.insert(0, b.get("text", ""))
            if b.get("type") == "tool_result":
                has_result = True
    return "\n".join(texts), has_result


def plan(body):
    text, has_result = last_user_text(body)
    tools = [t.get("name") for t in body.get("tools") or []]
    main = len(tools) > 3
    if not main:
        return [("text", "ok")], "end_turn"
    if has_result:
        prev = [m for m in body.get("messages") or [] if m.get("role") == "assistant"]
        last_tools = [b for b in (prev[-1].get("content") if prev else []) or [] if isinstance(b, dict) and b.get("type") == "tool_use"]
        if last_tools and last_tools[0].get("name") == "Write" and "/plans/" in last_tools[0]["input"].get("file_path", ""):
            return [("tool_use", "ExitPlanMode", {})], "tool_use"
        return [("text", "Done.")], "end_turn"
    if "[[E500]]" in text:
        return "E500", None
    if "[[WRITE]]" in text:
        return [("text", "Writing the file."), ("tool_use", "Write", {"file_path": "a.txt", "content": "hi\n"})], "tool_use"
    if "[[BASH]]" in text:
        return [("tool_use", "Bash", {"command": "ls", "description": "List files"})], "tool_use"
    if "[[TWO]]" in text:
        return [("tool_use", "Write", {"file_path": "b.txt", "content": "b\n"}),
                ("tool_use", "Bash", {"command": "rm -rf /tmp/nothing-here", "description": "Remove a folder"})], "tool_use"
    if "[[ASK]]" in text:
        return [("tool_use", "AskUserQuestion", {"questions": [{
            "question": "Which color?", "header": "Color", "multiSelect": False,
            "options": [{"label": "Red", "description": "Warm"}, {"label": "Blue", "description": "Cool"}]}]})], "tool_use"
    if "[[PLAN]]" in text:
        import re
        found = re.findall(r'(/[^"\s`\\]*/plans/[^"\s`\\]*\.md)', json.dumps(body))
        if found:
            return [("tool_use", "Write", {"file_path": found[0], "content": "# Plan\n1. Create a.txt\n"})], "tool_use"
        return [("tool_use", "ExitPlanMode", {})], "tool_use"
    if "[[TASK]]" in text:
        return [("tool_use", "Task", {"description": "Say ok", "prompt": "SUBAGENT: reply with ok", "subagent_type": "general-purpose"})], "tool_use"
    if "SUBAGENT:" in text:
        return [("text", "sub ok")], "end_turn"
    if "[[THINK]]" in text:
        return [("thinking", "The user wants ok."), ("text", "ok")], "end_turn"
    if "[[SLOW]]" in text:
        return [("slowtext", " ".join(["word%d" % i for i in range(60)]))], "end_turn"
    return [("text", "ok")], "end_turn"


def usage(inp=12, out=5):
    return {"input_tokens": inp, "output_tokens": out, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def _json(self, code, obj):
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.send_header("request-id", "req_mock")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        log({"t": time.time(), "method": "GET", "path": self.path})
        self._json(404, {"type": "error", "error": {"type": "not_found_error", "message": "mock"}})

    def do_POST(self):
        n = int(self.headers.get("content-length") or 0)
        raw = self.rfile.read(n)
        try:
            body = json.loads(raw or b"{}")
        except Exception:
            body = {}
        text, has_result = last_user_text(body)
        log({"t": time.time(), "method": "POST", "path": self.path, "model": body.get("model"),
             "stream": body.get("stream"), "ntools": len(body.get("tools") or []),
             "tools": [t.get("name") for t in body.get("tools") or []][:80],
             "nmsgs": len(body.get("messages") or []), "last_text": text[:300] + " ... " + text[-300:], "has_result": has_result,
             "thinking": body.get("thinking"),
             "shape": [(mm.get("role"), [b.get("type") for b in mm["content"]] if isinstance(mm.get("content"), list) else "str") for mm in body.get("messages") or []],
             "first_msg": json.dumps((body.get("messages") or [{}])[0])[:400], "system_head": json.dumps(body.get("system"))[:300]})
        if "count_tokens" in self.path:
            return self._json(200, {"input_tokens": 100})
        if not self.path.startswith("/v1/messages"):
            return self._json(404, {"type": "error", "error": {"type": "not_found_error", "message": "mock"}})
        blocks, stop = plan(body)
        if blocks == "E500":
            return self._json(500, {"type": "error", "error": {"type": "api_error", "message": "mock internal error"}})
        model = body.get("model", "mock")
        mid = "msg_" + uuid.uuid4().hex[:20]
        if not body.get("stream"):
            content = []
            for b in blocks:
                if b[0] in ("text", "slowtext"):
                    content.append({"type": "text", "text": b[1]})
                elif b[0] == "thinking":
                    content.append({"type": "thinking", "thinking": b[1], "signature": "sig"})
                else:
                    content.append({"type": "tool_use", "id": "toolu_" + uuid.uuid4().hex[:20], "name": b[1], "input": b[2]})
            return self._json(200, {"id": mid, "type": "message", "role": "assistant", "model": model,
                                    "content": content, "stop_reason": stop, "stop_sequence": None, "usage": usage()})
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("cache-control", "no-cache")
        self.send_header("connection", "close")
        self.end_headers()

        def ev(name, data):
            self.wfile.write(("event: %s\ndata: %s\n\n" % (name, json.dumps(data))).encode())
            self.wfile.flush()
        try:
            ev("message_start", {"type": "message_start", "message": {"id": mid, "type": "message", "role": "assistant",
                "model": model, "content": [], "stop_reason": None, "stop_sequence": None, "usage": usage(12, 1)}})
            for i, b in enumerate(blocks):
                kind = b[0]
                if kind in ("text", "slowtext"):
                    ev("content_block_start", {"type": "content_block_start", "index": i, "content_block": {"type": "text", "text": ""}})
                    parts = b[1].split(" ") if kind == "slowtext" else [b[1][: len(b[1]) // 2], b[1][len(b[1]) // 2:]]
                    for j, p in enumerate(parts):
                        chunk = p + (" " if kind == "slowtext" and j < len(parts) - 1 else "")
                        ev("content_block_delta", {"type": "content_block_delta", "index": i, "delta": {"type": "text_delta", "text": chunk}})
                        if kind == "slowtext":
                            time.sleep(0.25)
                elif kind == "thinking":
                    ev("content_block_start", {"type": "content_block_start", "index": i, "content_block": {"type": "thinking", "thinking": "", "signature": ""}})
                    ev("content_block_delta", {"type": "content_block_delta", "index": i, "delta": {"type": "thinking_delta", "thinking": b[1]}})
                    ev("content_block_delta", {"type": "content_block_delta", "index": i, "delta": {"type": "signature_delta", "signature": "c2ln"}})
                else:
                    tid = "toolu_" + uuid.uuid4().hex[:20]
                    ev("content_block_start", {"type": "content_block_start", "index": i, "content_block": {"type": "tool_use", "id": tid, "name": b[1], "input": {}}})
                    js = json.dumps(b[2])
                    ev("content_block_delta", {"type": "content_block_delta", "index": i, "delta": {"type": "input_json_delta", "partial_json": js[:10]}})
                    ev("content_block_delta", {"type": "content_block_delta", "index": i, "delta": {"type": "input_json_delta", "partial_json": js[10:]}})
                ev("content_block_stop", {"type": "content_block_stop", "index": i})
            ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None}, "usage": {"output_tokens": 7}})
            ev("message_stop", {"type": "message_stop"})
        except (BrokenPipeError, ConnectionResetError):
            log({"t": time.time(), "event": "client_closed_stream"})
        self.close_connection = True


ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
