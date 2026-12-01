#!/bin/zsh
# Live test (phase 1): real `claude -p` sessions in scratch/hook-test send events through the debug hook client
# to the release app, which runs with a temp data folder. Scratch-only payload logging (D6).
# usage: tools/phase1/run-live.sh <data-dir> <name> <permission-mode> <prompt>
set -u
cd "${0:A:h}/../../scratch/hook-test"
DATA=$1; NAME=$2; MODE=$3; PROMPT=$4
unset $(env | grep -oE '^(CLAUDE[A-Z_]*|AI_AGENT|BAGGAGE)') 2>/dev/null
export SESSIONNOTCH_SOCKET="$DATA/events.sock"
START=$(date +%s)
claude -p "$PROMPT" --permission-mode "$MODE" --max-turns 6 --model haiku < /dev/null > "$DATA/$NAME.out" 2>&1
print "$NAME exit=$? seconds=$(( $(date +%s) - START ))" >> "$DATA/runs.txt"
