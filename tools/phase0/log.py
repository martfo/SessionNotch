#!/usr/bin/python3 -I
# Scratch-only evidence hook (D6: the full payload is logged only because cwd is this scratch folder).
import json, os, sys, time
here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
raw = sys.stdin.read()
try:
    payload = json.loads(raw)
except Exception:
    payload = {"_unparsed": raw[:2000]}
env = {k: v for k, v in os.environ.items()
       if ("CLAUDE" in k or k.startswith("ANTHROPIC") or k in ("TERM_PROGRAM", "__CFBundleIdentifier"))
       and not any(s in k for s in ("TOKEN", "KEY", "SECRET", "AUTH", "EMAIL", "UUID", "MESSAGING", "BAGGAGE"))}
rec = {"ts": round(time.time(), 3), "ppid": os.getppid(), "env": env, "payload": payload}
with open(os.path.join(here, "events.jsonl"), "a") as f:
    f.write(json.dumps(rec) + "\n")
sys.exit(0)
