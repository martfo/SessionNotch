#!/bin/bash
# Scratch-only PermissionRequest test hook. decision.txt holds: allow | deny | none
here="$(cd "$(dirname "$0")/.." && pwd)"
cat > /dev/null
d="$(cat "$here/decision.txt" 2>/dev/null || echo none)"
echo "$(date +%s) decide=$d" >> "$here/decide.log"
case "$d" in
  allow) echo '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}' ;;
  deny)  echo '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"denied by scratch test hook"}}}' ;;
  *) : ;;
esac
exit 0
