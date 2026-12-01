#!/bin/zsh
# Live checks of the built app (F1.6, F1.8, AC1.1-9). Each check uses its own temp data folder (--data-dir).
# Events are fake metadata sent with the debug hook client (it honours SESSIONNOTCH_SOCKET).
# Usage: tools/phase1/app-checks.sh   (after ./build.sh and `swift build`)
set -uo pipefail
cd "${0:A:h}/../.."
REL=build/SessionNotch.app/Contents/MacOS/SessionNotch
DBG=.build/debug/SessionNotch
HOOK=.build/debug/sessionnotch-hook
PASS=0; FAIL=0
ok()  { print "PASS $1"; PASS=$((PASS+1)) }
bad() { print "FAIL $1"; FAIL=$((FAIL+1)) }
send() {  # send <dir> <event> <host id> [extra json]
  print -r -- "{\"hook_event_name\":\"$2\",\"session_id\":\"${3#local_}\",\"cwd\":\"/Users/demo/checks\"${4:-}}" |
    SESSIONNOTCH_SOCKET="$1/events.sock" CLAUDE_CODE_HOST_SESSION_ID="$3" $HOOK
}
K1=local_00000000-0000-4333-8444-555555555551   # U4: the reserved test prefix
K2=local_00000000-0000-4333-8444-555555555552

# AC1.8-6: two starts at the same time, from two build paths, one data folder.
D=$(mktemp -d -t snchk)
$REL --data-dir $D --log-events > $D/a.out 2>$D/a.err & A=$!
$DBG --data-dir $D --log-events > $D/b.out 2>$D/b.err & B=$!
sleep 2.5
RA=$(kill -0 $A 2>/dev/null && print run || print gone); RB=$(kill -0 $B 2>/dev/null && print run || print gone)
if [[ $RA == run && $RB == gone ]]; then WIN=$A; WOUT=$D/a.out; wait $B; EB=$?; LOSE=b
elif [[ $RA == gone && $RB == run ]]; then WIN=$B; WOUT=$D/b.out; wait $A; EB=$?; LOSE=a
else WIN=""; EB=99; fi
[[ -n $WIN && $EB == 0 ]] && ok "AC1.8-6 two starts (release + debug path): exactly one runs, the other exited 0 ($(cat $D/$LOSE.err))" || bad "AC1.8-6 two starts: release=$RA debug=$RB exit=$EB"
INO1=$(stat -f %i $D/events.sock)
$REL --data-dir $D 2>/dev/null; E3=$?
INO2=$(stat -f %i $D/events.sock)
[[ $E3 == 0 && $INO1 == $INO2 ]] && ok "AC1.8-6 a third start exits 0 and leaves the socket of the first (inode $INO1)" || bad "AC1.8-6 third start exit=$E3 inode $INO1 -> $INO2"
send $D UserPromptSubmit $K1; sleep 0.5
grep -q "event UserPromptSubmit key=$K1" $WOUT && ok "AC1.8-6 a hook event after that reaches the first instance" || bad "AC1.8-6 event did not reach the first instance"

# AC1.8-2: SIGTERM removes the socket and writes the snapshot.
send $D PreToolUse $K1 ',"tool_name":"AskUserQuestion"'; sleep 0.3
kill -TERM $WIN; wait $WIN; E=$?
[[ ! -e $D/events.sock && -s $D/snapshot.json && $E == 0 ]] && grep -q "$K1" $D/snapshot.json && ok "AC1.8-2 SIGTERM: socket removed, snapshot written with the row, exit 0" || bad "AC1.8-2 SIGTERM (exit $E)"
grep -q '"waits"' $D/snapshot.json && ok "AC1.6-4 the snapshot holds the row in waits" || bad "AC1.6-4 snapshot state"

# AC1.8-2: SIGINT.
$REL --data-dir $D & P=$!; sleep 1.5
send $D Stop $K1; sleep 0.3
kill -INT $P; wait $P; E=$?
[[ ! -e $D/events.sock && $E == 0 ]] && grep -q '"done"' $D/snapshot.json && ok "AC1.8-2 SIGINT: socket removed, snapshot written (row now done)" || bad "AC1.8-2 SIGINT (exit $E)"

# AC1.8-2: Quit (the menu item sends terminate: to NSApp; an Apple Event quit takes the same path).
$REL --data-dir $D & P=$!; sleep 1.5
send $D UserPromptSubmit $K2; sleep 0.3
# The Apple Event goes to an app by bundle id: skip when another SessionNotch instance runs, so it never quits that one.
if (( $(pgrep -f 'MacOS/SessionNotch' | wc -l) > 1 )); then
  print "SKIP AC1.8-2 Quit by Apple Event: another SessionNotch instance runs"; kill -TERM $P
else
  osascript -e 'tell application id "io.github.martfo.sessionnotch" to quit' >/dev/null 2>&1
fi
for i in {1..50}; do kill -0 $P 2>/dev/null || break; sleep 0.1; done
if kill -0 $P 2>/dev/null; then kill -TERM $P; wait $P; bad "AC1.8-2 Quit by Apple Event did not quit (closed with SIGTERM)"
else [[ ! -e $D/events.sock ]] && grep -q "$K2" $D/snapshot.json && ok "AC1.8-2 Quit: socket removed, snapshot written" || bad "AC1.8-2 Quit"; fi

# AC1.6-4: SIGKILL after a write; the next start has the rows of the last write.
rm -f $D/snapshot.json
$REL --data-dir $D & P=$!; sleep 1.5
send $D UserPromptSubmit $K1; send $D PreToolUse $K2 ',"tool_name":"AskUserQuestion"'
sleep 6
cp $D/snapshot.json $D/before-kill.json 2>/dev/null
kill -KILL $P; wait $P 2>/dev/null
grep -q "$K1" $D/before-kill.json && grep -q "$K2" $D/before-kill.json && ok "AC1.6-4 within 5 s of the change the snapshot holds both rows" || bad "AC1.6-4 no write within 6 s"
[[ -e $D/events.sock ]] && print "     (SIGKILL left a stale socket file, as expected)"
$REL --data-dir $D --log-events > $D/c.out 2>&1 & P=$!; sleep 1.5
[[ ! -e $D/events.sock ]] && bad "AC1.6-4 restart after SIGKILL: no socket" || ok "AC1.6-4 restart after SIGKILL replaces the stale socket and runs"
kill -TERM $P; wait $P
python3 -I -c "
import json,sys
a=json.load(open('$D/before-kill.json'))['store']['sessions']; b=json.load(open('$D/snapshot.json'))['store']['sessions']
# DF-1: a restored works row is unknown; every other state stays.
want=lambda s: 'unknown' if s=='works' else s
sys.exit(0 if sorted(a)==sorted(b) and all(want(a[k]['state'])==b[k]['state'] for k in a) else 1)" && ok "AC1.6-4 after SIGKILL and restart the rows are those of the last write (works restored as unknown, DF-1)" || bad "AC1.6-4 rows after restart differ"
F=$(stat -f %Lp $D/snapshot.json); [[ $F == 600 ]] && ok "AC1.6-3 snapshot mode 0600" || bad "AC1.6-3 snapshot mode $F"
xattr -p com.apple.metadata:com_apple_backup_excludeItem $D/snapshot.json >/dev/null 2>&1 && ok "AC1.6-6 snapshot excluded from backup (xattr set)" || bad "AC1.6-6 backup exclusion xattr missing"
rm -rf $D

# AC1.1-9: a socket path longer than 103 bytes stops the app with a message.
LONG=$(mktemp -d -t snlong)/$(printf 'p%.0s' {1..110})
OUT=$($REL --data-dir $LONG 2>&1); E=$?
[[ $E == 1 && $OUT == *"longer than 103 bytes"* ]] && ok "AC1.1-9 long socket path: the app stops with a message (exit 1)" || bad "AC1.1-9 long path: exit $E: $OUT"
rm -rf ${LONG:h}

print "app-checks: $PASS passed, $FAIL failed"
[[ $FAIL == 0 ]]
