import Foundation
import Testing
import SessionNotchCore

/// W-1 to W-3 with made-up times (mono seconds) and made-up ids.
@Suite struct WaitWatchTests {
    let wall = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ t: TimeInterval) -> Now { Now(mono: t, wall: wall.addingTimeInterval(t)) }

    /// A store with rows that start to wait at the given times (a Notification "elicitation_dialog" waits at once).
    func store(_ waits: [(String, TimeInterval)], desktop: Bool = true, working: [(String, TimeInterval)] = []) -> SessionStore {
        var s = SessionStore()
        for (name, t) in waits {
            let key = desktop ? "local_" + U(name) : U(name)
            s.apply(HookEvent(event: "UserPromptSubmit", key: key, sessionID: U(name), cwd: "/tmp/demo", ts: 1), now: at(t - 1))
            s.apply(HookEvent(event: "Notification", key: key, sessionID: U(name), cwd: "/tmp/demo",
                              notificationType: "elicitation_dialog", ts: 2), now: at(t))
        }
        for (name, t) in working {
            s.apply(HookEvent(event: "UserPromptSubmit", key: "local_" + U(name), sessionID: U(name), cwd: "/tmp/demo", ts: 1),
                    now: at(t))
        }
        return s
    }
    func rows(_ s: SessionStore, _ t: TimeInterval) -> [Session] { s.visible(now: at(t), filter: ListFilter()) }

    @Test func w1_alertOnceAfterTheLimit() {
        let s = store([("a", 100)])
        #expect(WaitWatch.due(rows(s, 279), now: at(279), after: 180, alerted: [:]).isEmpty)
        let due = WaitWatch.due(rows(s, 280), now: at(280), after: 180, alerted: [:])
        #expect(due.map(\.id) == ["local_" + U("a")])
        // Once alerted for this wait, it is not due again.
        let alerted = ["local_" + U("a"): 100.0]
        #expect(WaitWatch.due(rows(s, 900), now: at(900), after: 180, alerted: alerted).isEmpty)
        #expect(WaitWatch.nextDue(rows(s, 900), after: 180, alerted: alerted) == nil)
    }

    @Test func w1_aNewWaitAlertsAgain() {
        var s = store([("a", 100)])
        let key = "local_" + U("a")
        // The user answers (a tool runs), then the session waits again at 500.
        s.apply(HookEvent(event: "PostToolUse", key: key, sessionID: U("a"), cwd: "/tmp/demo", tool: "Bash", ts: 3), now: at(400))
        s.apply(HookEvent(event: "Notification", key: key, sessionID: U("a"), cwd: "/tmp/demo",
                          notificationType: "elicitation_dialog", ts: 4), now: at(500))
        let due = WaitWatch.due(rows(s, 680), now: at(680), after: 180, alerted: [key: 100])
        #expect(due.count == 1)
    }

    @Test func w1_nextDueIsTheEarliestUnalertedWait() {
        let s = store([("a", 100), ("b", 50)])
        #expect(WaitWatch.nextDue(rows(s, 60), after: 180, alerted: [:]) == 230)
        #expect(WaitWatch.nextDue(rows(s, 60), after: 180, alerted: ["local_" + U("b"): 50]) == 280)
    }

    @Test func w1_worksAndRestoredRowsNeverAlert() {
        var s = store([], working: [("w", 0)])
        #expect(WaitWatch.due(rows(s, 9999), now: at(9999), after: 60, alerted: [:]).isEmpty)
        // A waiting row restored from the snapshot ("as of") has no confirmed wait.
        s = store([("r", 0)])
        var row = rows(s, 10)[0]
        row.asOf = wall
        #expect(WaitWatch.waitStart(row) == nil && !WaitWatch.isLongWait(row, now: at(9999), after: 60))
    }

    @Test func w1_alertTextHoldsNoNames() {
        let one = WaitWatch.alertText(count: 1, longest: 200)
        #expect(one.title == "SessionNotch" && one.body == "1 session waits for you (the longest for 3 min)")
        let two = WaitWatch.alertText(count: 2, longest: 30)
        #expect(two.body == "2 sessions wait for you (the longest for 1 min)")
        #expect(!one.body.contains("demo") && !two.body.contains("/"))
    }

    @Test func w2_jumpTargetIsTheOldestOpenableWait() {
        let s = store([("new", 300), ("old", 100)], working: [("w", 50)])
        #expect(WaitWatch.jumpTarget(rows(s, 400))?.id == "local_" + U("old"))
        // A session outside the desktop app has no link: it is never the target.
        let cli = store([("c", 10)], desktop: false)
        #expect(WaitWatch.jumpTarget(cli.visible(now: at(400), filter: ListFilter(showOutsideDesktop: true))) == nil)
        #expect(WaitWatch.jumpTarget([]) == nil)
    }

    @Test func w3_rowAgeIsTheWaitingTimeAndTurnsLong() {
        var s = store([("a", 100)])
        let key = "local_" + U("a")
        // A later event that keeps the row waiting does not reset the waiting time.
        s.apply(HookEvent(event: "Notification", key: key, sessionID: U("a"), cwd: "/tmp/demo",
                          notificationType: "elicitation_dialog", ts: 3), now: at(500))
        let row = rows(s, 760).first { $0.id == key }!
        let t = RowText.make(row, now: at(760), longWaitAfter: 600)
        #expect(t.state == "waits for you" && t.age == "11 min" && t.longWait)
        let early = RowText.make(row, now: at(400), longWaitAfter: 600)
        #expect(early.age == "5 min" && !early.longWait)
        #expect(WaitWatch.nextLongWait(rows(s, 400), now: at(400), after: 600) == 700)
        #expect(WaitWatch.nextLongWait(rows(s, 760), now: at(760), after: 600) == nil)
        // Without a limit (older callers) the flag stays off.
        #expect(!RowText.make(row, now: at(760)).longWait)
    }

    @Test func settingsReadFallsBack() {
        #expect(WaitSettings.read(alertOn: nil, alertAfterMin: nil, sound: nil, notification: nil,
                                  longWaitAfterMin: nil, shortcutOn: nil) == .defaults)
        let d = WaitSettings.defaults
        #expect(d.alertOn && d.alertAfter == 180 && d.sound && !d.notification && d.longWaitAfter == 600 && d.shortcutOn)
        let odd = WaitSettings.read(alertOn: false, alertAfterMin: 7, sound: false, notification: true,
                                    longWaitAfterMin: 15, shortcutOn: false)
        #expect(!odd.alertOn && odd.alertAfter == 180 && !odd.sound && odd.notification && odd.longWaitAfter == 900 && !odd.shortcutOn)
    }
}

/// W-2: the user's own shortcut combination (made-up key presses).
@Suite struct ShortcutComboTests {
    @Test func defaultIsControlOptionCommandW() {
        let d = ShortcutCombo.defaults
        #expect(d.displayText == "⌃⌥⌘W" && d.keyCode == 13 && d.problem == nil)
        #expect(d.carbonModifiers == 0x100 | 0x800 | 0x1000)
    }

    @Test func displayUsesTheAppleOrder() {
        let c = ShortcutCombo(keyCode: 40, modifiers: [.command, .shift, .control], keyLabel: "K")
        #expect(c.displayText == "⌃⇧⌘K" && c.carbonModifiers == 0x100 | 0x200 | 0x1000)
    }

    @Test func aLetterNeedsControlOptionOrCommand() {
        #expect(ShortcutCombo(keyCode: 13, modifiers: [], keyLabel: "W").problem == .needsModifier)
        #expect(ShortcutCombo(keyCode: 13, modifiers: [.shift], keyLabel: "W").problem == .needsModifier)
        #expect(ShortcutCombo(keyCode: 13, modifiers: [.option], keyLabel: "W").problem == nil)
    }

    @Test func functionKeysMayStandAlone() {
        #expect(ShortcutCombo(keyCode: 96, modifiers: [], keyLabel: "F5").problem == nil)
        #expect(ShortcutCombo.label(keyCode: 96, characters: "\u{F708}") == "F5")
    }

    @Test func reservedKeysAreRefused() {
        for code: UInt32 in [53, 36, 48, 51, 117] {
            #expect(ShortcutCombo(keyCode: code, modifiers: [.command, .option], keyLabel: "x").problem == .reserved)
        }
        #expect(ShortcutCombo.Problem.reserved.text.hasSuffix("Choose another key."))
    }

    @Test func labelsFromTheTypedCharacter() {
        #expect(ShortcutCombo.label(keyCode: 13, characters: "w") == "W")
        #expect(ShortcutCombo.label(keyCode: 49, characters: " ") == "Space")
        #expect(ShortcutCombo.label(keyCode: 126, characters: nil) == "↑")
        #expect(ShortcutCombo.label(keyCode: 200, characters: "") == "key 200")
    }

    @Test func readFallsBackToTheDefault() {
        #expect(ShortcutCombo.read(keyCode: nil, modifiers: nil, keyLabel: nil) == .defaults)
        #expect(ShortcutCombo.read(keyCode: 13, modifiers: 0, keyLabel: "W") == .defaults)        // no modifier
        #expect(ShortcutCombo.read(keyCode: 999, modifiers: 8, keyLabel: "W") == .defaults)       // bad key code
        let k = ShortcutCombo.read(keyCode: 40, modifiers: 1 | 8, keyLabel: "K")
        #expect(k.displayText == "⌃⌘K")
    }
}
