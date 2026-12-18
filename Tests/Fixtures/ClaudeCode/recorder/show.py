"""Print a recording: python3 -I show.py FILE [N...] (N = 1-based line numbers to print in full)."""
import json, sys
lines = open(sys.argv[1]).read().splitlines()
full = set(int(x) for x in sys.argv[2:])
for i, l in enumerate(lines, 1):
    r = json.loads(l)
    body = r.get("json", r.get("text"))
    if full:
        if i in full:
            print("#%d %s %s" % (i, r["t"], r["dir"])); print(json.dumps(body, indent=1))
        continue
    j = r.get("json") or {}
    kind = "/".join(str(x) for x in [j.get("type"), j.get("subtype") or (j.get("request") or {}).get("subtype") or (j.get("event") or {}).get("type")] if x) if isinstance(j, dict) else ""
    print("#%d %6s %-4s %-28s %s" % (i, r["t"], r["dir"], kind, json.dumps(body)[:220]))
