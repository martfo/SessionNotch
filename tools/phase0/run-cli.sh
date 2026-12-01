#!/bin/bash
# Runs one headless claude -p test in this scratch folder with a clean env (no desktop session vars).
# usage: run-cli.sh <decision> <permission-mode> <file-name>
cd "$(dirname "$0")"
echo "$1" > decision.txt
unset $(env | grep -oE '^(CLAUDE[A-Z_]*|AI_AGENT|BAGGAGE)' )
claude -p "Use the Bash tool to run exactly: touch $3 . Then stop." --permission-mode "$2" --max-turns 4 --model haiku < /dev/null 2>&1 | tail -3
