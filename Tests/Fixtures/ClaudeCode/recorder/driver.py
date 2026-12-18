"""Drives `claude -p --input-format stream-json --output-format stream-json` and records both directions.

Usage: python3 -I driver.py SCENARIO
Each scenario gets a fresh git repo under ws/<scenario>, an isolated CLAUDE_CONFIG_DIR under cfg/,
and the mock API (mock_api.py). Recording: runs/<scenario>.jsonl, one object per line:
  {"t": seconds since start, "dir": "in"|"out"|"err"|"note", "json": {...}} or "text" for non-JSON.
"""
import json, os, queue, shutil, signal, socket, subprocess, sys, threading, tempfile, time
from shutil import which

ROOT = os.environ.get("RECORDER_WORK") or os.path.join(tempfile.gettempdir(), "vibediff-recorder")
TOOLS = os.path.dirname(os.path.abspath(__file__))
CLAUDE = os.environ.get("CLAUDE_BIN") or which("claude") or "claude"
BASE_ARGS = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def make_repo(path, files=None):
    if os.path.exists(path):
        shutil.rmtree(path)
    os.makedirs(path)
    subprocess.run(["git", "init", "-q"], cwd=path, check=True)
    for name, content in (files or {"README.md": "# Demo\n", "src/main.txt": "print hi\n"}).items():
        p = os.path.join(path, name)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(content)
    return path


class Mock:
    def __init__(self, name):
        self.port = free_port()
        self.log = os.path.join(ROOT, "runs", name + ".api.jsonl")
        if os.path.exists(self.log):
            os.remove(self.log)
        self.proc = subprocess.Popen([sys.executable, "-I", os.path.join(TOOLS, "mock_api.py"), str(self.port), self.log])
        for _ in range(50):
            try:
                socket.create_connection(("127.0.0.1", self.port), 0.2).close()
                return
            except OSError:
                time.sleep(0.1)

    def stop(self):
        self.proc.terminate()
        self.proc.wait(5)


def base_env(cfg, mock=None):
    env = {"HOME": os.environ["HOME"], "USER": os.environ.get("USER", "user"), "PATH": os.path.dirname(os.path.abspath(CLAUDE)) + ":/usr/bin:/bin:/usr/sbin:/sbin",
           "LANG": "en_US.UTF-8", "TMPDIR": os.environ.get("TMPDIR", "/tmp"), "SHELL": "/bin/zsh",
           "DISABLE_AUTOUPDATER": "1"}
    if cfg:
        env["CLAUDE_CONFIG_DIR"] = cfg
    if mock:
        env["ANTHROPIC_BASE_URL"] = "http://127.0.0.1:%d" % mock.port
        env["ANTHROPIC_API_KEY"] = "sk-ant-api03-mock-not-a-real-key"
    return env


class Session:
    def __init__(self, name, args, cwd, env, append=False):
        self.name = name
        self.rec_path = os.path.join(ROOT, "runs", name + ".jsonl")
        self.rec = open(self.rec_path, "a" if append else "w", buffering=1)
        self.t0 = time.time()
        self.q = queue.Queue()
        self.msgs = []
        self.on_control = None
        self.req_n = 0
        self.note("argv", {"argv": ["claude"] + args, "cwd": cwd})
        self.proc = subprocess.Popen([CLAUDE] + args, cwd=cwd, env=env, stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
        threading.Thread(target=self._read, args=(self.proc.stdout, "out"), daemon=True).start()
        threading.Thread(target=self._read, args=(self.proc.stderr, "err"), daemon=True).start()

    def _w(self, d, obj=None, text=None):
        row = {"t": round(time.time() - self.t0, 3), "dir": d}
        if obj is not None:
            row["json"] = obj
        else:
            row["text"] = text
        self.rec.write(json.dumps(row) + "\n")

    def note(self, what, extra=None):
        o = {"note": what}
        o.update(extra or {})
        self._w("note", o)

    def _read(self, f, d):
        for raw in iter(f.readline, b""):
            line = raw.decode("utf-8", "replace").rstrip("\n")
            try:
                obj = json.loads(line)
                self._w(d, obj)
                if d == "out":
                    self.q.put(obj)
            except ValueError:
                self._w(d, text=line)
        if d == "out":
            self.q.put({"type": "__eof__"})

    def send(self, obj):
        self._w("in", obj)
        self.proc.stdin.write((json.dumps(obj) + "\n").encode())
        self.proc.stdin.flush()

    def user(self, text, **extra):
        m = {"type": "user", "message": {"role": "user", "content": text}}
        m.update(extra)
        self.send(m)

    def control(self, request):
        self.req_n += 1
        rid = "req_%d" % self.req_n
        self.send({"type": "control_request", "request_id": rid, "request": request})
        return rid

    def wait(self, pred, timeout=60):
        end = time.time() + timeout
        while time.time() < end:
            try:
                m = self.q.get(timeout=0.2)
            except queue.Empty:
                continue
            self.msgs.append(m)
            if m.get("type") == "control_request" and self.on_control:
                resp = self.on_control(self, m)
                if resp is not None:
                    self.send(resp)
            if pred(m):
                return m
            if m.get("type") == "__eof__":
                return m
        self.note("wait_timeout")
        return None

    def result(self, timeout=60):
        return self.wait(lambda m: m.get("type") == "result", timeout)

    def drain(self, secs):
        self.wait(lambda m: False, secs)

    def close(self, how="eof", grace=15):
        self.note("close", {"how": how})
        try:
            if how == "eof":
                self.proc.stdin.close()
            elif how == "sigint":
                self.proc.send_signal(signal.SIGINT)
            elif how == "sigterm":
                self.proc.send_signal(signal.SIGTERM)
        except Exception as e:
            self.note("close_error", {"err": str(e)})
        try:
            rc = self.proc.wait(grace)
        except subprocess.TimeoutExpired:
            self.note("still_running_after_grace", {"grace": grace})
            self.proc.kill()
            rc = self.proc.wait(5)
        time.sleep(0.3)
        self.note("exit", {"code": rc})
        return rc


def ok_response(rid, response=None):
    return {"type": "control_response", "response": {"subtype": "success", "request_id": rid, "response": response or {}}}


def policy_allow_writes(ws):
    """Allow Write/Edit inside the workspace, deny everything else."""
    def on(s, m):
        req = m.get("request", {})
        if req.get("subtype") != "can_use_tool":
            return None
        inp = req.get("input", {})
        path = inp.get("file_path", "")
        full = os.path.realpath(os.path.join(ws, path)) if path else ""
        if req.get("tool_name") in ("Write", "Edit") and full.startswith(os.path.realpath(ws)):
            return ok_response(m["request_id"], {"behavior": "allow", "updatedInput": inp})
        return ok_response(m["request_id"], {"behavior": "deny", "message": "Denied by the spike host"})
    return on


SCENARIOS = {}


def scenario(f):
    SCENARIOS[f.__name__] = f
    return f


def setup(name, extra_args=(), files=None, mock=True, cfg=True):
    ws = make_repo(os.path.join(ROOT, "ws", name), files)
    cfgdir = None
    if cfg:
        cfgdir = os.path.join(ROOT, "cfg", name)
        if os.path.exists(cfgdir):
            shutil.rmtree(cfgdir)
        os.makedirs(cfgdir)
    m = Mock(name) if mock else None
    env = base_env(cfgdir, m)
    return ws, cfgdir, m, env


def run(name):
    os.makedirs(os.path.join(ROOT, "runs"), exist_ok=True)
    sys.path.insert(0, TOOLS)
    import scenarios  # noqa: F401  (registers into SCENARIOS)
    SCENARIOS[name]()


if __name__ == "__main__":
    sys.modules["driver"] = sys.modules[__name__]
    run(sys.argv[1])
