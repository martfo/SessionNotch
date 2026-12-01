#!/usr/bin/python3 -I
# Summarises a scratch events.jsonl (from log.py): per session, the events in order; per event, the payload
# keys and the identifying values. Prints keys and short metadata only, never prompt or tool text.
import json, sys, collections
path = sys.argv[1] if len(sys.argv) > 1 else "events.jsonl"
rows = [json.loads(l) for l in open(path)]
by_session = collections.OrderedDict()
keys = collections.defaultdict(set)
for r in rows:
    p = r["payload"]; e = p.get("hook_event_name", "?")
    keys[e].update(p.keys())
    sid = p.get("session_id", "?")
    by_session.setdefault(sid, {"entrypoint": r["env"].get("CLAUDE_CODE_ENTRYPOINT"),
                                "host_session_id": r["env"].get("CLAUDE_CODE_HOST_SESSION_ID"), "events": []})
    tag = e
    if p.get("tool_name"): tag += f"({p['tool_name']})"
    if p.get("notification_type"): tag += f"[{p['notification_type']}]"
    if e in ("SessionStart", "SessionEnd"): tag += f"<{p.get('source') or p.get('reason')}>"
    by_session[sid]["events"].append((round(r["ts"], 1), tag, p.get("permission_mode")))
print("# Sessions")
for sid, s in by_session.items():
    print(f"\n## {sid}  entrypoint={s['entrypoint']}  host_session_id={s['host_session_id']}")
    t0 = s["events"][0][0]
    for ts, tag, mode in s["events"]:
        print(f"  +{ts - t0:7.1f}s  {tag:40s} permission_mode={mode}")
print("\n# Payload keys per event")
for e in sorted(keys):
    print(f"{e}: {', '.join(sorted(keys[e]))}")
