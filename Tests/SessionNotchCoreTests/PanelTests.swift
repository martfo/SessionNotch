import Foundation
import Testing
import SessionNotchCore

/// F1.3, F1.4, F1.5: the parts that live in the core library. App-level checks are in `--ui-self-test`.
@Suite struct PanelTests {
    let utc = TimeZone(identifier: "UTC")!
    let id = "local_0b5d1e8a-1111-4222-8333-94445555abcd"

    func store(_ events: [(HookEvent, Double)]) -> SessionStore {
        var s = SessionStore()
        for (e, t) in events { s.apply(e, now: Now(mono: t, wall: Date(timeIntervalSince1970: 1_796_040_000 + t))) }
        return s
    }

    @Test func ac1_3_9_rowWithAndWithoutTitle() {
        let s = store([(HookEvent(event: "SessionStart", key: id, cwd: "/Users/x/Flows", source: "startup", ts: 1), 0)])
        let now = Now(mono: 120, wall: Date(timeIntervalSince1970: 1_796_040_120))
        let t = RowText.make(s.sessions[id]!, now: now, timeZone: utc)
        #expect(t.primary == "Flows")
        #expect(t.secondary == "12:00 · …abcd")   // start time HH:MM and the last 4 characters of the id
        #expect(t.state == "done")
        #expect(t.age == "2 min")
        var s2 = s
        s2.apply(HookEvent(event: "UserPromptSubmit", key: id, title: "Fix the flow", ts: 2), now: now)
        let t2 = RowText.make(s2.sessions[id]!, now: now, timeZone: utc)
        #expect(t2.primary == "Fix the flow")
        #expect(t2.secondary == "Flows")
        #expect(t2.state == "works")
        #expect(t2.age == "now")
    }

    @Test func ac1_3_12_hideNamesShowsStateAndAgeOnly() {
        let s = store([(HookEvent(event: "UserPromptSubmit", key: id, cwd: "/Users/x/Client Project", title: "Client X", ts: 1), 0)])
        let t = RowText.make(s.sessions[id]!, now: Now(mono: 5, wall: Date()), hideNames: true)
        #expect(t.primary == nil && t.secondary == nil)
        #expect(t.state == "works" && t.age == "now")
    }

    @Test func ac1_3_10_startedByText() {
        let parent = "local_0b5d1e8a-1111-4222-8333-000000000001"
        let s = store([
            (HookEvent(event: "UserPromptSubmit", key: parent, cwd: "/x/AI", title: "Hub", ts: 1), 0),
            (HookEvent(event: "PostToolUse", key: parent, tool: "mcp__ccd_session__start_session", ts: 2), 10),
            (HookEvent(event: "SessionStart", key: id, cwd: "/x/AI", source: "startup", ts: 3), 10.4),
        ])
        let t = RowText.make(s.sessions[id]!, now: Now(mono: 11, wall: Date()), timeZone: utc)
        #expect(t.secondary?.hasSuffix(" · started by Hub") == true)
    }

    @Test func ac1_3_5_listScrollsAndStaysInsideTheScreen() {
        let m = PanelMetrics(hasNotch: false, notchWidth: 0, notchHeight: 0, maxHeight: 300)
        #expect(m.expandedSize(rows: 3).height == PanelMetrics.headerHeight + 3 * PanelMetrics.rowHeight + 10)
        let big = PanelMetrics(hasNotch: false, notchWidth: 0, notchHeight: 0, maxHeight: 2000)
        #expect(big.expandedSize(rows: 50).height == big.expandedSize(rows: PanelMetrics.visibleRows).height)
        #expect(m.expandedSize(rows: 50).height == 300)
        #expect(PanelMetrics.visibleRows == 8)
    }

    @Test func ac1_3_14_countsAndHookStatus() {
        let s = store([
            (HookEvent(event: "UserPromptSubmit", key: "a", ts: 1), 0),
            (HookEvent(event: "UserPromptSubmit", key: "b", ts: 1), 0),
            (HookEvent(event: "PreToolUse", key: "c", tool: "AskUserQuestion", ts: 1), 0),
            (HookEvent(event: "Stop", key: "d", ts: 1), 0),
        ])
        #expect(s.workingCount == 2 && s.waitingCount == 1 && s.doneCount == 1)
        let with = #"{"env":{"X":"1"},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"'/Users/u/Library/Application Support/SessionNotch/bin/sessionnotch-hook' 2>/dev/null || true"}]}]}}"#
        let without = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/local/bin/other"}]}]}}"#
        #expect(HookSettings.containsSessionNotchEntry(Data(with.utf8)))
        #expect(!HookSettings.containsSessionNotchEntry(Data(without.utf8)))
        #expect(!HookSettings.containsSessionNotchEntry(Data("{}".utf8)))
        #expect(!HookSettings.containsSessionNotchEntry(Data("not json".utf8)))
    }

    @Test func ac1_3_15_ageStringChangesAtMostOncePerMinute() {
        var changes = 0
        var last = RowText.ageText(0)
        for s in stride(from: 0.0, through: 3600, by: 1) {
            let t = RowText.ageText(s)
            if t != last { changes += 1; last = t }
        }
        #expect(changes == 60)   // "now", "1 min" ... "59 min", "1 h": one change per minute
    }

    // MARK: F1.4

    @Test func ac1_4_1_and_4_linkForADesktopKey() {
        #expect(SessionLink.url(forKey: id)?.absoluteString == "claude://claude.ai/epitaxy/" + id)
        let real = "local_a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c19"
        #expect(SessionLink.url(forKey: real)?.absoluteString == "claude://claude.ai/epitaxy/" + real)
    }

    @Test func ac1_4_4_noLinkForAnyOtherKey() {
        let bad = ["0f0e0d0c-0b0a-4909-8807-060504030201", "local_", "local_abc",
                   "local_A1B2C3D4-E5F6-4A7B-8C9D-0E1F2A3B4C19", "local_a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c1",
                   "local_a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c199", "xlocal_a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c19",
                   "local_a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c19\n", "local_a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c1g",
                   "local_a1b2c3d4xe5f6-4a7b-8c9d-0e1f2a3b4c19", "local_../../../etc/passwd-0000-0000-000000",
                   "local_a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c19?x=1", "local_ａ1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c19"]
        for k in bad { #expect(SessionLink.url(forKey: k) == nil, "\(k)") }
    }

    @Test func ac1_4_2_rowWithoutDesktopIdIsNotClickable() {
        let s = store([(HookEvent(event: "UserPromptSubmit", key: "0f0e0d0c-0b0a-4909-8807-060504030201", ts: 1), 0),
                       (HookEvent(event: "UserPromptSubmit", key: id, ts: 1), 0)])
        #expect(s.sessions["0f0e0d0c-0b0a-4909-8807-060504030201"]?.hasDesktopID == false)
        #expect(s.sessions[id]?.hasDesktopID == true)
    }

    @Test func ac1_4_5_titleIsPlainText() throws {
        let title = "[x](https://example.com)"
        let s = store([(HookEvent(event: "UserPromptSubmit", key: id, title: title, ts: 1), 0)])
        #expect(RowText.make(s.sessions[id]!, now: Now(mono: 1, wall: Date())).primary == title)
        // Every Text in the panel view is built with Text(verbatim:), so no string is parsed as Markdown or a link.
        let src = try String(contentsOf: repoRoot.appendingPathComponent("Sources/SessionNotch/PanelView.swift"), encoding: .utf8)
        let texts = src.components(separatedBy: "Text(").dropFirst()
        #expect(!texts.isEmpty)
        for t in texts { #expect(t.hasPrefix("verbatim:"), "Text( without verbatim: \(t.prefix(40))") }
        #expect(!src.contains("AttributedString") && !src.contains("Link("))
    }

    // MARK: F1.5

    @Test func ac1_5_pulseOncePerEntryAndAlertGoesWithTheLastWait() {
        var s = SessionStore()
        s.apply(HookEvent(event: "UserPromptSubmit", key: "a", ts: 1), now: at(0))
        #expect(s.waitEntriesTotal == 0)
        s.apply(HookEvent(event: "PreToolUse", key: "a", tool: "AskUserQuestion", ts: 2), now: at(1))
        #expect(s.waitEntriesTotal == 1)                       // AC1.5-1: one pulse
        s.apply(HookEvent(event: "PermissionRequest", key: "a", tool: "AskUserQuestion", ts: 3), now: at(2))
        s.apply(HookEvent(event: "Notification", key: "a", notificationType: "permission_prompt", ts: 4), now: at(7))
        s.tick(now: at(60))
        #expect(s.waitEntriesTotal == 1)                       // AC1.5-2: no second pulse while it stays
        s.apply(HookEvent(event: "PermissionRequest", key: "b", tool: "Bash", ts: 5), now: at(61))
        s.tick(now: at(65))
        #expect(s.waitEntriesTotal == 2 && s.waitingCount == 2)
        s.apply(HookEvent(event: "PostToolUse", key: "a", tool: "AskUserQuestion", ts: 6), now: at(66))
        #expect(s.waitingCount == 1)
        s.apply(HookEvent(event: "Stop", key: "b", ts: 7), now: at(67))
        #expect(s.waitingCount == 0)                           // AC1.5-3: the pill shows no alert count at 0
        #expect(s.waitEntriesTotal == 2)
    }
}
