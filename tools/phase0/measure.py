#!/usr/bin/python3 -I
# A6 timing: wall time per hook call (fork + exec + run), N runs per case. Synthetic payloads only.
import json, os, socket, subprocess, sys, tempfile, threading, time, statistics
HOOK = sys.argv[1]
N = int(sys.argv[2]) if len(sys.argv) > 2 else 100
small = json.dumps({"session_id": "00000000-test", "transcript_path": "/tmp/x.jsonl", "cwd": "/tmp/scratch",
    "permission_mode": "default", "hook_event_name": "PreToolUse", "tool_name": "Bash",
    "tool_input": {"command": "ls -la", "description": "synthetic"}, "tool_use_id": "toolu_test"}).encode()
big = json.dumps({"session_id": "00000000-test", "cwd": "/tmp/scratch", "hook_event_name": "PostToolUse",
    "tool_name": "Read", "tool_response": "x" * 1_000_000}).encode()

def run(cmd, payload, env):
    ts = []
    for _ in range(N):
        t = time.perf_counter()
        subprocess.run(cmd, input=payload, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        ts.append(time.perf_counter() - t)
    ts.sort()
    return {"mean_ms": round(statistics.mean(ts) * 1000, 2), "p95_ms": round(ts[int(N * .95) - 1] * 1000, 2),
            "max_ms": round(ts[-1] * 1000, 2)}

tmp = tempfile.mkdtemp(prefix="sn-")
base = {"PATH": "/usr/bin:/bin", "HOME": os.environ["HOME"]}
out = {"runs_per_case": N, "hook": os.path.basename(HOOK), "cases": {}}
out["cases"]["baseline /usr/bin/true"] = run(["/usr/bin/true"], small, base)
out["cases"]["hook, default path, app not running (no folder)"] = run([HOOK], small, base)
dead = os.path.join(tmp, "dead.sock")
s = socket.socket(socket.AF_UNIX); s.bind(dead); s.close()          # socket file, nobody listening
out["cases"]["hook, stale socket file, no listener"] = run([HOOK], small, dict(base, SESSIONNOTCH_SOCKET=dead))
live = os.path.join(tmp, "live.sock")
srv = socket.socket(socket.AF_UNIX); srv.bind(live); srv.listen(64)
got = []
def serve():
    while True:
        try: c, _ = srv.accept()
        except OSError: return
        got.append(c.recv(65536)); c.close()
threading.Thread(target=serve, daemon=True).start()
out["cases"]["hook, live listener"] = run([HOOK], small, dict(base, SESSIONNOTCH_SOCKET=live))
out["live_listener_lines_received"] = len(got)
out["live_listener_sample_line"] = got[0].decode() if got else None
held = os.path.join(tmp, "held.sock")
h = socket.socket(socket.AF_UNIX); h.bind(held); h.listen(1)          # listens, never accepts
out["cases"]["hook, listener that never accepts"] = run([HOOK], small, dict(base, SESSIONNOTCH_SOCKET=held))
out["cases"]["hook, 1 MB payload, no app"] = run([HOOK], big, base)
print(json.dumps(out, indent=2))
