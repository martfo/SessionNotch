#!/usr/bin/python3 -I
"""AC1.8-9 and AC1.8-8 (lsof half): 50 sessions, 20 events per second for 60 s against the release app.

Usage: tools/phase1/load-test.py <app binary> [seconds]
Runs the app with --data-dir in a new temp folder, sends wire lines (protocol v2) over the Unix socket,
measures user+system CPU time / wall time with `ps`, checks `lsof -a -p <pid> -i`, quits the app with SIGTERM,
and compares the snapshot with `<app> --replay` of the same events (the pure reducer).
Fake metadata only: no prompt, tool input or transcript text exists in this test.
"""
import json, os, signal, socket, subprocess, sys, tempfile, time

app = sys.argv[1]
seconds = int(sys.argv[2]) if len(sys.argv) > 2 else 60
rate, sessions = 20, 50
data = tempfile.mkdtemp(prefix="snload-")
sock = os.path.join(data, "events.sock")
events_file = os.path.join(data, "events.jsonl")

def cpu_seconds(pid):
    t = subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    m, s = t.split(":")
    return int(m) * 60 + float(s)

proc = subprocess.Popen([app, "--data-dir", data], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
for _ in range(100):
    if os.path.exists(sock): break
    time.sleep(0.05)
time.sleep(1.0)

cycle = [("UserPromptSubmit", None), ("PreToolUse", "Bash"), ("PostToolUse", "Bash"),
         ("PreToolUse", "AskUserQuestion"), ("PostToolUse", "AskUserQuestion"), ("Stop", None), ("SubagentStop", None)]
if len(sys.argv) > 3 and sys.argv[3] == "noask":   # diagnosis only: no "waits" entries, so no pulse
    cycle = [c for c in cycle if c[1] != "AskUserQuestion"]
keys = ["local_00000000-0000-4000-%04x-%012x" % (0x8000 + i, i) for i in range(sessions)]   # U4: test prefix
step = [0] * sessions
sent, failed = 0, 0
out = open(events_file, "w")
cpu0, wall0 = cpu_seconds(proc.pid), time.monotonic()
total = rate * seconds
for n in range(total):
    target = wall0 + n / rate
    d = target - time.monotonic()
    if d > 0: time.sleep(d)
    i = n % sessions
    name, tool = cycle[step[i] % len(cycle)]
    step[i] += 1
    ev = {"v": 2, "event": name, "key": keys[i], "session_id": keys[i][len("local_"):], "cwd": "/Users/demo/load/s%02d" % i,
          "permission_mode": "default", "ts": round(time.time(), 3)}
    if tool: ev["tool"] = tool
    if name == "UserPromptSubmit": ev["title"] = "Load session %d round %d" % (i, step[i] // len(cycle))
    if name == "SubagentStop": ev["agent_type"] = ""
    line = json.dumps(ev, separators=(",", ":")) + "\n"
    try:
        c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        c.settimeout(0.5)
        c.connect(sock)
        c.sendall(line.encode())
        c.close()
        sent += 1
        out.write(line)
    except OSError:
        failed += 1
out.close()
wall = time.monotonic() - wall0
cpu = cpu_seconds(proc.pid) - cpu0
time.sleep(0.5)
lsof = subprocess.run(["lsof", "-a", "-p", str(proc.pid), "-i"], capture_output=True, text=True).stdout
time.sleep(6)   # one snapshot write (at most one per 5 s)
proc.send_signal(signal.SIGTERM)
proc.wait(timeout=10)

snap = json.load(open(os.path.join(data, "snapshot.json")))
got = sorted("%s %s %s %s" % (k, s["state"], os.path.basename(s.get("cwd") or "?"), s.get("title") or "-")
             for k, s in snap["store"]["sessions"].items())
rep = subprocess.run([app, "--replay", events_file], capture_output=True, text=True).stdout.split("\n")
want = sorted(l for l in rep if l.strip())

print("AC1.8-9 load test")
print("  sessions=%d rate=%d/s duration=%ds events sent=%d failed=%d" % (sessions, rate, seconds, sent, failed))
print("  app cpu (user+sys)=%.2fs wall=%.1fs cpu/wall=%.2f%% (limit 5%%)" % (cpu, wall, 100 * cpu / wall))
print("  rows in snapshot=%d rows from pure reducer=%d equal=%s" % (len(got), len(want), got == want))
print("  socket removed after SIGTERM=%s exit code=%d" % (not os.path.exists(sock), proc.returncode))
print("AC1.8-8 lsof -a -p %d -i output lines: %d%s" % (proc.pid, len([l for l in lsof.splitlines() if l.strip()]),
                                                       "" if not lsof.strip() else "\n" + lsof))
ok = failed == 0 and cpu / wall <= 0.05 and got == want and not lsof.strip()
if got != want:
    for a, b in zip(got, want):
        if a != b: print("  differs: app=%s reducer=%s" % (a, b)); break
print("RESULT", "PASS" if ok else "FAIL")
subprocess.run(["rm", "-rf", data])
sys.exit(0 if ok else 1)
