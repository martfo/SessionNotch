#!/bin/zsh
# Builds build/SessionNotch.app and build/sessionnotch-hook.
# It installs nothing: no copy to /Applications, no login item, no change to Claude settings.
#
# Signing: with a fixed code-signing identity, macOS keeps the Accessibility grant across rebuilds.
# The identity name comes from, in this order:
#   1. the environment variable SESSIONNOTCH_SIGN_IDENTITY
#   2. the first line of the file signing.local beside this script (git-ignored, never committed)
# Without a name, or if codesign cannot use the identity, the build signs ad hoc and says so.
set -euo pipefail
cd "${0:A:h}"

swift build -c release --product SessionNotch
swift build -c release --product sessionnotch-hook
APP=build/SessionNotch.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers"
cp .build/release/SessionNotch "$APP/Contents/MacOS/SessionNotch"
cp .build/release/sessionnotch-hook "$APP/Contents/Helpers/sessionnotch-hook"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp .build/release/sessionnotch-hook build/sessionnotch-hook

IDENTITY="${SESSIONNOTCH_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" && -f signing.local ]]; then
  IDENTITY="$(head -n 1 signing.local | tr -d '\r')"
fi

sign_all() {  # $1 = identity ("-" for ad hoc)
  codesign --force --sign "$1" --identifier io.github.martfo.sessionnotch-hook build/sessionnotch-hook &&
  codesign --force --sign "$1" --identifier io.github.martfo.sessionnotch-hook "$APP/Contents/Helpers/sessionnotch-hook" &&
  codesign --force --sign "$1" --identifier io.github.martfo.sessionnotch "$APP"
}

if [[ -n "$IDENTITY" ]]; then
  if sign_all "$IDENTITY"; then
    echo "signed with the identity \"$IDENTITY\""
  else
    echo "signing: codesign could not use the identity \"$IDENTITY\" (error above); signed ad hoc instead" >&2
    sign_all -
  fi
else
  sign_all -
  echo "signing: no identity set (SESSIONNOTCH_SIGN_IDENTITY or signing.local); signed ad hoc, so a rebuild loses the Accessibility grant"
fi
codesign --verify --strict "$APP"
echo "built $APP and build/sessionnotch-hook"
