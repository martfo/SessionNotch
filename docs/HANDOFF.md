# SessionNotch handoff (after phase 1)

Notes for a developer who picks up the code. The design decisions (D-numbers) and acceptance criteria (AC-numbers)
named in comments come from the project's design documents, which are not part of this repository.

## State

- Public repository: martfo/SessionNotch; pushes go through the hub.
- Branch `main`. Build: `./build.sh`. Tests: `./test.sh` (all tests plus 15 UI self-test checks).
- Signing: `./build.sh` signs with the identity named in `SESSIONNOTCH_SIGN_IDENTITY`, else on the first line of
  `signing.local` (gitignored; never commit a personal identity name). Without a name, or if `codesign` cannot use it,
  it signs ad hoc and prints one line. Ad hoc signing makes the designated requirement a code hash, so each rebuild
  loses the Accessibility grant. A fixed identity (a self-signed "Code Signing" certificate is enough) keeps the
  requirement `identifier "io.github.martfo.sessionnotch" and certificate root = H"…"` across rebuilds. Keep the
  bundle id. The first signed build can show a keychain dialog; only the user answers it. Never grant or reset TCC
  permissions from a script.
- Waiting sessions (W-1 to W-3, `WaitWatch.swift`): an alert once per wait after a limit (sound by default; a
  notification only when turned on, and it never holds a name), the global shortcut (default ⌃⌥⌘W, recorded in Settings; Carbon hot key, no
  permission) that opens the oldest waiting desktop session or else the list, and a waiting row's age counted from the
  start of its wait with a "long wait" colour past a limit. Only the live instance (no `--data-dir`, no `--sample`)
  alerts and registers the shortcut, so probe and test runs stay silent.
- Seen and cycle (W-4, `SeenMarks` and `ShortcutCycle` in `WaitWatch.swift`): opening a session through the shortcut
  or a row click marks its present wait as "seen" (in memory only, keyed by the wait start; never in the snapshot or on
  the wire). A seen row shows "waits · seen" in a quiet colour, gives no alert and no long-wait colour, and counts apart
  from the unseen waits. A press opens the oldest unseen wait; with none left, the next row with a link in the list
  order, wrapping to the top. The mark ends with the wait (and at once on UserPromptSubmit, Stop, StopFailure,
  SessionEnd). The app marks when it sends the link; it cannot see whether the desktop app shows the session.
- Login item (L-1, `LoginItem.swift` in both targets): Settings → General → "Start SessionNotch at login", off by
  default. It uses only `SMAppService.mainApp` (no helper, no LaunchAgents file, no script) and starts the app where it
  is. The switch shows the status macOS reports, re-read when Settings becomes active; only the user's click calls
  register or unregister. Probe, sample and test runs disable the switch. "Reset to defaults" does not touch it.
  `SessionNotch --print-login-item-status` only reads the status. Before any registration it reads `notFound`, not
  `notRegistered`, so the UI shows that state as a plain "off" line.
- Possible question (D21, U10): on Stop only, the hook program reads `last_assistant_message` in memory and sends one
  boolean, `text_question`: the last character that is not white space or closing markup is `?` or `？`. The wire,
  snapshot (`possibleQuestion`), logs and evidence hold only the boolean. The row shows "possible question" and waits
  while Settings → "Show a possible question as a wait" is on; a D20 wrap-up question wins. It ends at the next
  UserPromptSubmit, PreToolUse or PostToolUse. Known limit (U10-6): the value is an estimate. A closing courtesy
  question gives "waits"; a question in the middle of a message gives "done".
- `swift test` runs zero tests with the Command Line Tools; the tests are the executable target `SessionNotchTests`
  (see Package.swift). `./test.sh` also builds the debug and release hook clients, because tests run them.
- `scratch/` (gitignored) holds a local hook test folder for `claude -p` runs; its `.claude/settings.json` is a copy
  of `tools/phase1/scratch-hook-settings.json` with `/path/to/SessionNotch` replaced by the clone's path.
- `Tests/Fixtures/desktop-events.jsonl` is synthetic; `tools/make-desktop-fixture.py` writes it. Do not commit
  events, logs, snapshots or screenshots from real sessions.

## Protocol (v2)

One JSON line per event over `~/Library/Application Support/SessionNotch/events.sock`. Fields: `v` (2), `event`,
`key` (`local_…` id from env `CLAUDE_CODE_HOST_SESSION_ID`, else the payload session id), `session_id`, `cwd`,
`permission_mode`, `tool`, `notification_type`, `source`, `reason`, `agent_type`, `title`, `ts`, and the booleans
`question` (D20, wrap-up only) and `text_question` (D21, Stop only). Fixed sets for
event, source, reason, notification type and permission mode; limits 200 (tool, agent type), 120 (title), 1024 (cwd).
The app checks the same on receive. Only a debug build honours `SESSIONNOTCH_SOCKET`.

The hook client waits at most 25 ms for the first byte of stdin and 0.4 s in all, drops input over 1 MiB, sends with
a 40 ms cap, prints nothing and exits 0.

## Install

`SessionNotch --install-hooks` copies the hook client to `~/Library/Application Support/SessionNotch/bin/` and adds one
matcher group per event (12 events) to `~/.claude/settings.json` with the command
`'<path>' 2>/dev/null || true` and timeout 2. It writes a dated backup first. `--uninstall-hooks` removes exactly
that text again (byte-equal), and keeps the hook client unless `--purge`. A record of what install created is
`bin/install-record.json`.

## Facts that matter

- In `claude -p` a PermissionRequest with no decision ends by Stop after ~302 s (no PostToolUse).
- The panel's capture exclusion works for `screencapture` on macOS 26.3. A Teams share is not checked.
- The pulse is a Core Animation layer; entries within 2 s share one pulse (CPU under load 7.2 % → 3.0 %).
- `tools/phase1/app-checks.sh` quits one instance by Apple Event; it skips that check when another instance runs.
- Screenshots: capture only the panel's own window (`screencapture -x -o -l <window id>`, the id from
  `--print-window-info`), from `--sample` in a temp `--data-dir` with `--allow-capture` and the run-only
  `--position`/`--align` flags. Never use a region capture: it can hold whatever is behind the panel.
- `./test.sh` gives every test process a temp home folder and socket, so no test reaches a running app. Event keys must be
  `local_<uuid>` or a UUID, and session ids a UUID; use `U("name")` in tests for a fixed made-up UUID.
