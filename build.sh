#!/bin/zsh
# Builds build/SessionNotch.app (ad-hoc signed) and build/sessionnotch-hook.
# It installs nothing: no copy to /Applications, no login item, no change to Claude settings.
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
codesign --force --sign - --identifier io.github.martfo.sessionnotch-hook build/sessionnotch-hook
codesign --force --sign - --identifier io.github.martfo.sessionnotch-hook "$APP/Contents/Helpers/sessionnotch-hook"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "built $APP and build/sessionnotch-hook"
