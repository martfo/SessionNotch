# SessionNotch

SessionNotch is a small macOS menu-bar app for people who run several Claude Code sessions at once. It shows each
session in a panel at the top centre of the screen: at the notch, or below the centre of the menu bar on a display
without a notch.

Each row shows one of three states:

- **works**: a turn is running.
- **waits for you**: the session needs your answer, for example a permission request or a question.
- **done**: the turn has ended.

The pill shows how many sessions work and, in orange, how many wait. When a session starts to wait, the pill pulses
once. There is no sound and no system notification. For a session of the Claude desktop app, a click on its row
opens that session.

SessionNotch is not affiliated with, endorsed by or supported by Anthropic. "Claude" and "Claude Code" are names of
Anthropic products; this project only reads the hook events that Claude Code sends to commands you configure.

## Requirements

- macOS 14 or later (built and tested on Apple Silicon).
- The Xcode Command Line Tools with Swift 6.2 or later (`xcode-select --install`). Full Xcode is not needed.
- Claude Code (the CLI or the desktop app) for the events.

There is no release binary. Build the app from source.

## Build and test

```sh
git clone <this repository>
cd SessionNotch
./build.sh     # makes build/SessionNotch.app (ad-hoc signed) and build/sessionnotch-hook
./test.sh      # runs all tests, then the UI self-test (add --no-ui to skip the UI part)
```

`swift test` finds no tests with only the Command Line Tools. The tests are an executable target, and `./test.sh` is
the one test command.

`build.sh` installs nothing. It does not copy anything to `/Applications`, does not add a login item and does not
change your Claude settings.

To see the panel with made-up sessions, without any hook:

```sh
build/SessionNotch.app/Contents/MacOS/SessionNotch --sample
```

## Connect it to Claude Code

The app gets its events from a Claude Code hook. The installer adds one hook entry for each of 12 hook events to your
user settings file, `~/.claude/settings.json`. It copies the hook program to
`~/Library/Application Support/SessionNotch/bin/`.

1. See what the install would change. This writes nothing:

   ```sh
   build/SessionNotch.app/Contents/MacOS/SessionNotch --install-hooks --dry-run
   ```

2. Install. The installer writes a dated backup of the settings file beside it first, then adds only the hook
   entries. Every other byte of the file stays the same.

   ```sh
   build/SessionNotch.app/Contents/MacOS/SessionNotch --install-hooks
   ```

3. Start the app:

   ```sh
   build/SessionNotch.app/Contents/MacOS/SessionNotch &
   ```

The hooks take effect in sessions that already run. When the app does not run, the hook command ends at once and
does nothing; it never prints and always exits 0, so a session is not blocked or slowed.

To remove the hooks (dry run first; the result is the original file, byte for byte):

```sh
build/SessionNotch.app/Contents/MacOS/SessionNotch --uninstall-hooks --dry-run
build/SessionNotch.app/Contents/MacOS/SessionNotch --uninstall-hooks --purge
```

`--purge` also removes the hook program. Use `--settings <file>` and `--bin-dir <folder>` to try the installer on
copies first.

## Privacy design

- **Metadata only.** The hook program reads the hook event from Claude Code and sends on only the event name, the
  session id, the working folder, the permission mode, the tool name, the notification type, the session title and
  a time. It never sends prompt text, tool input or output, messages or transcript paths. The same check runs again
  in the app on receive.
- **One exception: a question flag.** For one tool only, the desktop app's turn wrap-up
  (`mcp__ccd_turn__wrap_up`), the hook program checks whether the call holds a question (its `ask` field is not
  empty). It sends only that yes or no. It never sends, stores or logs the question text, its length or a hash
  of it, and it reads no other tool's input. The app then shows the session as "question for you" instead of
  "done" until your next prompt.
- **No network code.** The app and the hook program contain no network code and open no network connection. They
  talk over a Unix domain socket in `~/Library/Application Support/SessionNotch/`, which only your user can open.
- **Local state.** The app keeps a small snapshot of the list in the same folder (mode 0600, excluded from backups)
  so that the list survives a restart. It holds the same metadata and nothing more.
- **Screen sharing.** The panel asks macOS to exclude it from screenshots and screen sharing. "Hide names" in the
  menu shows only the state and the time of each row.

## Options

`--sample`, `--expanded`, `--hide-names`, `--log-events` (prints one metadata line per event to stdout),
`--data-dir <folder>`, `--allow-capture` (allows screenshots of the panel), `--print-window-info`, `--ui-self-test`,
`--replay <file>`, and `--install-hooks` / `--uninstall-hooks` with `--dry-run`, `--settings`, `--bin-dir`,
`--hook-binary` and `--purge`.

## Source layout

| Path | Contents |
|---|---|
| `Sources/SessionNotchCore/` | Wire format and privacy filter, the session state model, snapshot, socket server and client, installer |
| `Sources/HookClient/` | `sessionnotch-hook`, the command that Claude Code runs |
| `Sources/SessionNotch/` | The AppKit and SwiftUI app: panel, menu, installer command, UI self-test |
| `Tests/` | The tests, synthetic event fixtures and settings-file fixtures |
| `tools/` | Development scripts: timing, load test, live checks, the fixture generator |

The settings files in `tools/` use `/path/to/SessionNotch` as a placeholder; replace it with your clone's path.

## Licence

Copyright (C) 2026 the SessionNotch authors.

SessionNotch is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
version. It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied
warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See [LICENSE](LICENSE) for the full text.
