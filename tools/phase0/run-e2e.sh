#!/bin/bash
# End-to-end: a headless run (bypass mode, harmless command) with a fake desktop id in the env.
cd "$(dirname "$0")"
unset $(env | grep -oE '^(CLAUDE[A-Z_]*|AI_AGENT|BAGGAGE)' )
export CLAUDE_CODE_HOST_SESSION_ID=local_e2e-test-0001
claude -p "Use the Bash tool to run exactly: ls . Then stop." --permission-mode bypassPermissions --max-turns 4 --model haiku < /dev/null 2>&1 | tail -1
