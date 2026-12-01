#!/bin/zsh
# Runs every test: the Swift Testing suite (unit and integration), then the app-level UI self-test.
# See Package.swift for why this is not `swift test`. Option --no-ui skips the UI self-test (it shows the panel
# with sample data for about 4 seconds).
set -euo pipefail
cd "${0:A:h}"
UI=1
ARGS=()
for a in "$@"; do if [[ "$a" == "--no-ui" ]]; then UI=0; else ARGS+=("$a"); fi; done
swift build --product sessionnotch-hook >/dev/null
swift build -c release --product sessionnotch-hook >/dev/null
export SESSIONNOTCH_TEST_HOOK="$PWD/.build/debug/sessionnotch-hook"
export SESSIONNOTCH_TEST_RELEASE_HOOK="$PWD/.build/release/sessionnotch-hook"
# U2: tests and checks must never reach the live app. Every process below gets a temp home folder (the release
# hook resolves its socket from it) and a temp socket path (the debug hook honours SESSIONNOTCH_SOCKET).
SANDBOX=$(mktemp -d /tmp/sntest.XXXXXX)
trap 'rm -rf "$SANDBOX"' EXIT
export SESSIONNOTCH_TEST_LIVE_DIR="$HOME/Library/Application Support/SessionNotch"
swift build --product SessionNotchTests >/dev/null
CFFIXED_USER_HOME="$SANDBOX" SESSIONNOTCH_SOCKET="$SANDBOX/e.sock" .build/debug/SessionNotchTests "${ARGS[@]}"
if [[ $UI == 1 && ${#ARGS[@]} == 0 ]]; then
  swift build --product SessionNotch >/dev/null
  CFFIXED_USER_HOME="$SANDBOX" SESSIONNOTCH_SOCKET="$SANDBOX/e.sock" .build/debug/SessionNotch --sample --ui-self-test \
    --data-dir "$SANDBOX/ui"
fi
