import AppKit
import SessionNotchCore

/// `--ui-self-test`: checks of the app target that the core tests cannot reach (AC1.3-12, -15, AC1.4-2, -6,
/// AC1.8-10). Prints one line per check and quits with exit code 0 (all pass) or 1. `./test.sh` runs it.
@MainActor
enum UISelfTest {
    static func run(delegate: AppDelegate) {
        var results: [(String, Bool, String)] = []
        func check(_ name: String, _ ok: Bool, _ note: String = "") { results.append((name, ok, note)) }
        let model = delegate.model
        let panel = delegate.panel!.window

        check("AC1.3-15 panel cannot become key", !panel.canBecomeKey && !panel.canBecomeMain)
        check("AC1.3-15 panel is non-activating", panel.styleMask.contains(.nonactivatingPanel))
        check("AC1.3-12 panel excluded from capture (sharingType none)", panel.sharingType == .none)
        if let screen = NSScreen.screens.first {
            let f = panel.frame
            check("AC1.3-15 pill on the menu bar screen, centred", abs(f.midX - screen.frame.midX) <= 1 && screen.frame.contains(f),
                  "frame \(f) screen \(screen.frame)")
            check("AC1.3-7 pill top at or below the menu bar", f.maxY <= screen.frame.maxY)
        }
        check("AC1.3-15 no age timer while the list is closed", !model.ageTimerRunning)
        model.expanded = true
        check("AC1.3-15 age timer runs while the list is open", model.ageTimerRunning)
        model.expanded = false
        check("AC1.3-15 age timer stops when the list closes", !model.ageTimerRunning)

        let rows = model.sessions
        // U5: the 9 sample rows include 2 old "done" rows, which the default list does not show.
        check("U5 sample list shows 7 rows, no done row", rows.count == 7 && !rows.contains { $0.state == .done },
              "\(rows.count)")
        let defaultFilter = model.filter
        model.expanded = true
        model.setFilterForRun(ListFilter(showDone: true))
        check("U5 Show done sessions shows all 9 rows", model.sessions.count == 9, "\(model.sessions.count)")
        check("U9 the sample question row shows 'question for you'",
              model.sessions.contains { model.text(for: $0).state == "question for you" })
        check("U10 the sample plain-text question row shows 'possible question'",
              model.sessions.contains { model.text(for: $0).state == "possible question" })
        // U10-5: the switch off turns that row "done"; on again, it waits.
        model.setWaitSettingsForRun(WaitSettings(possibleQuestionAsWait: false))
        let offOK = model.sessions.contains { $0.id.hasSuffix("0009") && $0.state == .done }
        model.setWaitSettingsForRun(.defaults)
        check("U10-5 the switch moves the possible question between done and waits",
              offOK && model.sessions.contains { $0.id.hasSuffix("0009") && $0.state == .waits })
        model.setFilterForRun(defaultFilter)
        // W-3: the sample row that has waited about 10 min shows the long-wait flag at a 5 min limit; the 95 s and 200 s rows do not.
        model.setWaitSettingsForRun(WaitSettings(longWaitAfter: 300))
        let waiting = model.sessions.filter { $0.state == .waits && $0.asOf == nil }
        let longRows = waiting.filter { model.text(for: $0).longWait }
        check("W-3 long wait: only the row that waited about 10 min has the long-wait colour (limit 5 min)",
              longRows.map(\.id) == ["local_00000000-0000-4000-8000-000000000003"], "\(longRows.map(\.id))")
        check("W-3 a waiting row's age is its waiting time",
              waiting.contains { $0.id.hasSuffix("0001") && model.text(for: $0).age == "1 min" })
        // W-2: the shortcut target is the oldest wait; a test run neither registers the shortcut nor alerts.
        check("W-2 the shortcut target is the oldest waiting session",
              WaitWatch.jumpTarget(model.sessions)?.id == "local_00000000-0000-4000-8000-000000000003")
        check("W-1, W-2 a test run makes no sound and holds no shortcut",
              !model.alertsEnabledForRun && delegate.shortcut?.isRegistered != true && model.shortcutResult == nil)
        check("W-2 the shortcut combination reads with its default", model.shortcutCombo.problem == nil,
              model.shortcutCombo.displayText)
        // W-4: the sample marks row 0001 as visited. It shows "waits · seen" and leaves the wait count; the next press
        // opens the oldest unseen wait.
        model.setWaitSettingsForRun(.defaults)
        let seenRow = model.sessions.first { $0.id.hasSuffix("0001") }
        check("W-4-3 the visited row shows 'waits · seen', quiet, not long, and leaves the wait count",
              seenRow.map { model.text(for: $0).state == "waits · seen" && model.text(for: $0).seen
                  && !model.text(for: $0).longWait } == true && model.seenWaitsCount == 1,
              "\(model.waitsCount) unseen, \(model.seenWaitsCount) seen")
        check("W-4-1 the next press opens the oldest unseen wait",
              ShortcutCycle.next(model.sessions, seen: model.seen, after: model.cyclePosition)?.id
                  == "local_00000000-0000-4000-8000-000000000003")
        // L-1-8: a test run shows the login item switch disabled and never calls register or unregister.
        if let li = delegate.settingsWindow?.loginItem {
            li.userSet(true)   // must do nothing in a test run
            check("L-1-8 a test run cannot change the login item", !li.allowed && !li.ui.switchEnabled
                  && li.ui.note == LoginItemUI.testRunNote, "\(LoginItemMonitor.read())")
        } else {
            check("L-1-8 a test run cannot change the login item", false, "no Settings window controller")
        }
        model.expanded = false
        let saved = UserDefaults.standard.object(forKey: "hideNames") as? Bool
        model.hideNames = true
        check("Hide names for this run is not saved to the user's setting",
              UserDefaults.standard.object(forKey: "hideNames") as? Bool == saved)
        check("AC1.3-12 Hide names: no title and no folder in any row",
              rows.allSatisfy { model.text(for: $0).primary == nil && model.text(for: $0).secondary == nil })
        model.hideNames = false
        check("AC1.3-9 names back when Hide names is off", rows.allSatisfy { model.text(for: $0).primary != nil })

        let menu = delegate.statusItem.menu!
        delegate.menuNeedsUpdate(menu)
        let titles = menu.items.map(\.title)
        check("S-1 menu: counts, hooks, Hide names, Allow screenshots, Settings…, Quit; list switches moved to Settings",
              titles.contains { $0.contains("wait ·") && $0.contains("work ·") && !$0.contains("done") } &&
              titles.contains("Hide names") && titles.contains("Allow screenshots for 60 seconds") &&
              titles.contains("Settings…") && titles.contains("Quit SessionNotch") &&
              !titles.contains("Show done sessions") && !titles.contains("Clear done rows"),
              titles.joined(separator: " | "))
        check("AC1.3-14 hook line in the menu", titles.contains { $0.hasPrefix("Hooks") || $0.hasPrefix("No hook") })

        if let first = rows.first {
            model.markCouldNotOpen(first.id)
            check("AC1.4-6 row shows 'could not open'", model.text(for: first).state == "could not open")
        }

        check("S-7 the header menu button has the menu", model.showMenu != nil && model.openSettings != nil)
        check("Rev 2 change 7: the first start shows today's position",
              model.panelSettings == PanelSettings.defaults || ProcessInfo.processInfo.arguments.contains("--position"))

        // S-8, S-11, S-23: a position change takes effect at once (run only, never saved).
        let savedPanel = model.panelSettings
        let screen = NSScreen.screens.first!
        model.setPanelSettingsForRun(PanelSettings(position: .bottom))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            check("S-11 Bottom: the pill sits at the bottom inside the visible frame",
                  panel.frame.minY < screen.frame.midY && screen.visibleFrame.contains(panel.frame), "\(panel.frame)")
            model.setPanelSettingsForRun(PanelSettings(position: .left))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            check("S-19 Left: an upright pill at the left edge",
                  panel.frame.minX < screen.frame.midX && panel.frame.height > panel.frame.width, "\(panel.frame)")
            model.setPanelSettingsForRun(PanelSettings(position: .inMenuBar))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            // S-23 (revised): judge the frame against the obstacles the app saw. Another window in the bar centre
            // (for example a second SessionNotch that sits in the bar) leaves "no space", and stepping below is right.
            let verdict = MenuBarCheck.verify(delegate.panel!.placementInput(on: screen), frame: panel.frame)
            check("S-23 In the menu bar: in the bar when room exists, below the bar only when there is no space",
                  verdict.ok, verdict.note)
            model.setPanelSettingsForRun(savedPanel)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            check("S-8 back to the saved position", model.panelSettings == savedPanel)
        }

        // U8: the menu action lifts the capture exclusion, and it returns by itself (0.5 s here, 60 s in use).
        model.allowCapture(for: 0.5)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            check("U8 screenshots allowed: sharingType readOnly, mark shown",
                  panel.sharingType == .readOnly && model.captureAllowedUntil != nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            check("U8 the exclusion returns by itself", panel.sharingType == .none && model.captureAllowedUntil == nil)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 3.3) {
            if let first = rows.first {
                check("AC1.4-6 'could not open' goes after 3 s", model.text(for: first).state != "could not open")
            }
            // A real click is not posted: a missed click would land in the user's front app. "App not active after
            // a click" is a manual check; the two checks above prove the panel cannot activate.
            var failed = 0
            for (name, ok, note) in results {
                // S-23 always prints its geometry, so a pass records why the pill sits where it sits.
                let showNote = !note.isEmpty && (!ok || name.hasPrefix("S-23"))
                print((ok ? "PASS " : "FAIL ") + name + (showNote ? " (\(note))" : ""))
                if !ok { failed += 1 }
            }
            print("UI self-test: \(results.count - failed) of \(results.count) checks passed")
            fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
