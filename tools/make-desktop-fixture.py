#!/usr/bin/env python3
"""Writes Tests/Fixtures/desktop-events.jsonl: a synthetic desktop-app event log for the tests.

Every value is made up. The scenario has the same shape as the hook metadata of the Claude desktop app:
one parent session that starts three child sessions with the start_session tool, permission requests that
the user answers, one request that clears by itself after 2.11 s, one question that never gets an answer,
and a SubagentStop with an empty agent type. Each row holds metadata only: the payload key NAMES, never values.

usage: python3 tools/make-desktop-fixture.py   (from the repository root)
"""
import json

BASE = 1_700_000_000.0
CWD = "/Users/demo/project"
PARENT = "local_00000000-0000-4000-8000-0000000000a1"
CHILD = ["local_00000000-0000-4000-8000-0000000000b%d" % i for i in (1, 2, 3)]
SID = {PARENT: "10000000-0000-4000-8000-0000000000a1"}
SID.update({k: "10000000-0000-4000-8000-0000000000b%d" % i for i, k in enumerate(CHILD, 1)})

COMMON = ["cwd", "hook_event_name", "prompt_id", "scratchpad_dir", "session_id", "transcript_path"]
KEYS = {
    "SessionStart": ["cwd", "hook_event_name", "scratchpad_dir", "session_id", "source", "transcript_path"],
    "UserPromptSubmit": COMMON + ["permission_mode", "prompt"],
    "PreToolUse": COMMON + ["effort", "permission_mode", "tool_input", "tool_name", "tool_use_id"],
    "PostToolUse": COMMON + ["duration_ms", "effort", "permission_mode", "tool_input", "tool_name", "tool_response",
                             "tool_use_id"],
    "PermissionRequest": COMMON + ["effort", "permission_mode", "tool_input", "tool_name"],
    "Notification": COMMON + ["message", "notification_type"],
    "Stop": COMMON + ["background_tasks", "effort", "last_assistant_message", "permission_mode", "session_crons",
                      "stop_hook_active"],
    "SubagentStop": COMMON + ["agent_id", "agent_transcript_path", "agent_type", "background_tasks", "effort",
                              "permission_mode", "session_crons", "stop_hook_active"],
}
MODE_EVENTS = {"UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop", "SubagentStop"}


def row(t, event, host, tool=None, note=None, source=None, agent=None, title_len=0):
    keys = list(KEYS[event])
    if tool and tool.startswith("mcp__") and event in ("PreToolUse", "PostToolUse", "PermissionRequest"):
        keys.append("mcp_server")
    r = {"t": round(BASE + t, 3), "hook_event_name": event, "session_id": SID[host], "cwd": CWD}
    if event in MODE_EVENTS:
        r["permission_mode"] = "default"
    for k, v in (("tool_name", tool), ("notification_type", note), ("source", source), ("agent_type", agent)):
        if v is not None:
            r[k] = v
    r.update({"has_session_title": title_len > 0, "session_title_len": title_len, "payload_keys": sorted(keys),
              "host_session_id": host, "env_session_id": SID[host], "entrypoint": "claude-desktop"})
    return r


P, (C1, C2, C3) = PARENT, CHILD
START = "mcp__ccd_session__start_session"
rows = [
    # An unknown event name: the app makes no row for it.
    {"t": BASE, "hook_event_name": "SelfTest", "session_id": "x", "cwd": "/tmp", "has_session_title": False,
     "session_title_len": 0, "payload_keys": ["cwd", "hook_event_name", "prompt", "session_id"],
     "host_session_id": P, "env_session_id": SID[P], "entrypoint": "claude-desktop"},
    row(1.0, "UserPromptSubmit", P),
    # A request that the user answers after 8 s: "waits" at 4 s (16.0), before the notification at 5.9 s.
    row(11.0, "PreToolUse", P, tool="Bash"),
    row(12.0, "PermissionRequest", P, tool="Bash"),
    row(17.9, "Notification", P, note="permission_prompt"),
    row(20.0, "PostToolUse", P, tool="Bash"),
    # Child 1: one request answered after 6.79 s, then Stop.
    row(25.0, "PreToolUse", P, tool=START),
    row(26.0, "PostToolUse", P, tool=START),
    row(26.5, "SessionStart", C1, source="startup"),
    row(27.0, "UserPromptSubmit", C1),
    row(28.0, "PreToolUse", C1, tool="Bash"),
    row(29.0, "PermissionRequest", C1, tool="Bash"),
    row(34.9, "Notification", C1, note="permission_prompt"),
    row(35.79, "PostToolUse", C1, tool="Bash"),
    row(40.0, "Stop", C1),
    # Child 2: a question that never gets an answer.
    row(45.0, "PreToolUse", P, tool=START),
    row(46.0, "PostToolUse", P, tool=START),
    row(46.4, "SessionStart", C2, source="startup"),
    row(47.0, "UserPromptSubmit", C2),
    row(48.0, "PreToolUse", C2, tool="AskUserQuestion"),
    row(48.1, "PermissionRequest", C2, tool="AskUserQuestion"),
    # Child 3: works, stops, then a SubagentStop with an empty agent type (still done).
    row(50.0, "PreToolUse", P, tool=START),
    row(51.0, "PostToolUse", P, tool=START),
    row(51.5, "SessionStart", C3, source="startup"),
    row(52.0, "UserPromptSubmit", C3),
    row(53.0, "PreToolUse", C3, tool="Bash"),
    row(54.0, "PostToolUse", C3, tool="Bash"),
    row(55.0, "Stop", C3),
    row(56.0, "SubagentStop", C3, agent=""),
    # The parent: a request that clears by itself after 2.11 s never shows "waits".
    row(70.0, "PreToolUse", P, tool="Bash", title_len=36),
    row(72.5, "PermissionRequest", P, tool="Bash", title_len=36),
    row(74.61, "PostToolUse", P, tool="Bash", title_len=36),
    row(80.0, "PreToolUse", P, tool="mcp__ccd_turn__update_plan", title_len=36),
    row(80.1, "PostToolUse", P, tool="mcp__ccd_turn__update_plan", title_len=36),
    # The parent: a request that the user answers after 60.07 s.
    row(90.0, "PreToolUse", P, tool="Bash", title_len=36),
    row(91.0, "PermissionRequest", P, tool="Bash", title_len=36),
    row(96.9, "Notification", P, note="permission_prompt", title_len=36),
    row(151.07, "PostToolUse", P, tool="Bash", title_len=36),
    row(152.0, "PreToolUse", P, tool="Read", title_len=36),
    row(152.2, "PostToolUse", P, tool="Read", title_len=36),
]

with open("Tests/Fixtures/desktop-events.jsonl", "w") as f:
    for r in rows:
        f.write(json.dumps(r) + "\n")
print("wrote %d rows" % len(rows))
