import Foundation
import Testing
import SessionNotchCore

/// F1.2 state model. Test names carry the AC ids they prove.
@Suite struct SessionStoreTests {
    static let host = "local_0b5d1e8a-1111-4222-8333-944455556666"

    func ev(_ name: String, _ key: String = "s1", sid: String? = nil, tool: String? = nil, note: String? = nil,
            source: String? = nil, reason: String? = nil, agent: String? = nil, title: String? = nil,
            cwd: String? = "/w/proj", ts: Double = 1) -> HookEvent {
        HookEvent(event: name, key: key, sessionID: sid ?? key, cwd: cwd, permissionMode: "default", tool: tool,
                  notificationType: note, source: source, reason: reason, agentType: agent, title: title, ts: ts)
    }

    // MARK: AC1.2-1, -16, -17

    @Test func ac1_2_1_promptAndToolEventsGiveWorks() {
        for name in ["UserPromptSubmit", "PreToolUse", "PostToolUse"] {
            var s = SessionStore()
            s.apply(ev("SessionStart", source: "startup"), now: at(0))
            s.apply(ev(name, tool: "Bash"), now: at(1))
            #expect(s.sessions["s1"]?.state == .works, "\(name)")
        }
    }

    @Test func ac1_2_16_stopGivesDoneFailureGivesWorksSubagentStopNoChange() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("Stop"), now: at(1))
        #expect(s.sessions["s1"]?.state == .done)
        for agent in ["", "general-purpose", "Explore"] {
            s.apply(ev("SubagentStop", agent: agent), now: at(2))
            #expect(s.sessions["s1"]?.state == .done)
        }
        s.apply(ev("PostToolUseFailure", tool: "Bash"), now: at(3))
        #expect(s.sessions["s1"]?.state == .works)
        s.apply(ev("SubagentStop", agent: ""), now: at(4))
        #expect(s.sessions["s1"]?.state == .works)
        s.apply(ev("StopFailure"), now: at(5))
        #expect(s.sessions["s1"]?.state == .done)
        s.apply(ev("PermissionDenied", tool: "Bash"), now: at(6))
        #expect(s.sessions["s1"]?.state == .works)
    }

    /// AC1.2-6 (Rev 1) and OP5 of phase 0: SubagentStop with an empty agent type after Stop keeps "done".
    @Test func ac1_2_6_subagentStopAfterStopStaysDone() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("Stop"), now: at(10))
        s.apply(ev("SubagentStop", agent: ""), now: at(18))
        #expect(s.sessions["s1"]?.state == .done)
    }

    @Test func ac1_2_17_sessionStartRules() {
        var s = SessionStore()
        s.apply(ev("SessionStart", source: "startup"), now: at(0))
        #expect(s.sessions["s1"]?.state == .done)
        #expect(s.sessions["s1"]?.title == nil)
        s.apply(ev("UserPromptSubmit"), now: at(1))
        s.apply(ev("SessionStart", source: "compact"), now: at(2))
        #expect(s.sessions["s1"]?.state == .works)   // known key: no change
        s.apply(ev("SessionStart", "r1", source: "resume"), now: at(3))
        #expect(s.sessions["r1"] == nil)               // resume of a new key: no row yet
        s.apply(ev("PreToolUse", "r1", tool: "Read"), now: at(4))
        #expect(s.sessions["r1"]?.state == .works)
        var t = SessionStore()
        t.apply(ev("SessionStart", "r2", source: "resume"), now: at(0))
        t.apply(ev("UserPromptSubmit", "r2"), now: at(1))
        #expect(t.sessions["r2"]?.state == .works)
    }

    @Test func ac1_2_7_newSessionHasNoTitle() {
        var s = SessionStore()
        s.apply(ev("SessionStart", source: "startup"), now: at(0))
        #expect(s.sessions["s1"]?.title == nil)
        #expect(s.sessions["s1"]?.label == "proj")
    }

    // MARK: AC1.2-13, -14, -15, -4 (waits)

    @Test func ac1_2_13_questionToolsWaitAtOnce() {
        for (name, tool) in [("PreToolUse", "AskUserQuestion"), ("PermissionRequest", "AskUserQuestion"),
                             ("PreToolUse", "ExitPlanMode"), ("PermissionRequest", "ExitPlanMode")] {
            var s = SessionStore()
            s.apply(ev("UserPromptSubmit"), now: at(0))
            s.apply(ev(name, tool: tool), now: at(1))
            #expect(s.sessions["s1"]?.state == .waits, "\(name) \(tool)")
        }
    }

    @Test func ac1_2_13_otherToolWaitsAfterTheLimit() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("PreToolUse", tool: "Bash"), now: at(1))
        s.apply(ev("PermissionRequest", tool: "Bash"), now: at(2))
        #expect(s.sessions["s1"]?.state == .works)
        #expect(s.nextDeadline() == 2 + SessionStore.waitLimit)
        s.tick(now: at(2 + SessionStore.waitLimit - 0.01))
        #expect(s.sessions["s1"]?.state == .works)
        s.tick(now: at(2 + SessionStore.waitLimit))
        #expect(s.sessions["s1"]?.state == .waits)
        #expect(SessionStore.waitLimit == 4)
    }

    @Test func ac1_2_3_requestThatClearsInTimeNeverWaits() {
        let events = [(ev("UserPromptSubmit"), 0.0), (ev("PreToolUse", tool: "Bash"), 1),
                      (ev("PermissionRequest", tool: "Bash"), 1.2), (ev("PostToolUse", tool: "Bash"), 3.3)]
        let states = trace(events, key: "s1").map(\.1)
        #expect(!states.contains(.waits))
        #expect(states.last == .works)
    }

    @Test func ac1_2_14_matchingToolOrTurnEventEndsTheRequest() {
        let enders: [HookEvent] = [ev("PostToolUse", tool: "Bash"), ev("PostToolUseFailure", tool: "Bash"),
                                   ev("PermissionDenied", tool: "Bash"), ev("Stop"), ev("StopFailure"),
                                   ev("UserPromptSubmit"), ev("SessionEnd", reason: "other")]
        for end in enders {
            var s = SessionStore()
            s.apply(ev("UserPromptSubmit"), now: at(0))
            s.apply(ev("PermissionRequest", tool: "Bash"), now: at(1))
            s.tick(now: at(6))
            #expect(s.sessions["s1"]?.state == .waits)
            s.apply(end, now: at(7))
            #expect(s.sessions["s1"]?.state != .waits, "\(end.event)")
            #expect(s.sessions["s1"]?.requests.isEmpty ?? true)
        }
    }

    @Test func ac1_2_14_otherToolEventsDoNotEndTheRequest() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("PermissionRequest", tool: "Bash"), now: at(1))
        s.apply(ev("PreToolUse", tool: "Read"), now: at(2))       // a subagent or a parallel tool
        s.apply(ev("PostToolUse", tool: "Read"), now: at(3))
        #expect(s.sessions["s1"]?.state == .works)                // still pending: timer continues
        s.tick(now: at(5))
        #expect(s.sessions["s1"]?.state == .waits)
        s.apply(ev("PreToolUse", tool: "Grep"), now: at(6))
        s.apply(ev("PostToolUse", tool: "Grep"), now: at(7))
        #expect(s.sessions["s1"]?.state == .waits)                // "waits" stays
        s.apply(ev("SubagentStop", agent: "Explore"), now: at(8))
        #expect(s.sessions["s1"]?.state == .waits)
    }

    @Test func ac1_2_4_waitingNotificationGivesWaitsAtOnce() {
        for type in ["permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input"] {
            var s = SessionStore()
            s.apply(ev("UserPromptSubmit"), now: at(0))
            s.apply(ev("Notification", note: type), now: at(10))
            #expect(s.sessions["s1"]?.state == .waits, "\(type)")
            s.apply(ev("PostToolUse", tool: "mcp__x__y"), now: at(20))
            #expect(s.sessions["s1"]?.state == .works, "a notification wait ends on the next tool event")
        }
    }

    @Test func ac1_2_4_notificationPromotesAPendingRequestEarly() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("PermissionRequest", tool: "Bash"), now: at(1))
        s.apply(ev("Notification", note: "permission_prompt"), now: at(2))
        #expect(s.sessions["s1"]?.state == .waits)
    }

    @Test func ac1_2_15_lateNotificationAndOtherTypesChangeNothing() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("PermissionRequest", tool: "Bash"), now: at(1))
        s.apply(ev("PostToolUse", tool: "Bash"), now: at(2))
        s.apply(ev("Notification", note: "permission_prompt"), now: at(3.5))   // within 2 s of PostToolUse, no request
        #expect(s.sessions["s1"]?.state == .works)
        let before = s.sessions["s1"]
        s.apply(ev("Notification", note: "idle_prompt"), now: at(100))
        s.apply(ev("Notification", note: "auth_success"), now: at(101))
        #expect(s.sessions["s1"] == before, "state and age unchanged")
        var t = SessionStore()
        t.apply(ev("Notification", note: "idle_prompt"), now: at(0))
        #expect(t.count == 0)
    }

    @Test func ac1_2_5_stopLeavesWaits() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("PreToolUse", tool: "AskUserQuestion"), now: at(1))
        s.apply(ev("Stop"), now: at(2))
        #expect(s.sessions["s1"]?.state == .done)
    }

    // MARK: AC1.2-8, -18, -21 (time and end)

    @Test func ac1_2_8_sessionEndRemovesRowExceptClearOnDesktopKey() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("SessionEnd", reason: "other"), now: at(1))
        #expect(s.count == 0)
        let h = Self.host
        s.apply(ev("UserPromptSubmit", h, sid: "cli-1"), now: at(2))
        s.apply(ev("SessionEnd", h, sid: "cli-1", reason: "clear"), now: at(3))
        #expect(s.sessions[h]?.state == .done)
        s.apply(ev("SessionStart", h, sid: "cli-2", source: "clear"), now: at(4))
        #expect(s.sessions[h]?.sessionID == "cli-2")
        s.apply(ev("SessionEnd", h, sid: "cli-2", reason: "logout"), now: at(5))
        #expect(s.count == 0)
    }

    /// AC1.2-18 as changed by DF-3, DF-4 and DF-5 (hub build note, 1 December 2026).
    @Test func ac1_2_18_silentWorksTurnsUnknownWaitsNeverExpiresDoneGoesAfter12h() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit", "w"), now: at(0))
        s.apply(ev("PreToolUse", "q", tool: "AskUserQuestion"), now: at(0))
        s.apply(ev("Stop", "d"), now: at(0))
        s.tick(now: at(31 * 60))
        #expect(s.sessions["w"]?.state == .unknown)      // never "done" without Stop, StopFailure or SessionEnd
        #expect(RowText.make(s.sessions["w"]!, now: at(31 * 60)).state == "no event for 31 min")
        #expect(s.workingCount == 0 && s.unknownCount == 1)
        s.tick(now: at(12 * 3600))
        #expect(s.sessions["d"]?.state == .done)
        s.tick(now: at(12 * 3600 + 1))
        #expect(s.sessions["d"] == nil)
        #expect(s.sessions["w"] == nil)                   // DF-5: "unknown" goes after 12 hours, like "done"
        s.tick(now: at(30 * 24 * 3600))
        #expect(s.sessions["q"]?.state == .waits)
        s.apply(ev("Stop", "d"), now: at(30 * 24 * 3600 + 5))
        #expect(s.sessions["d"]?.state == .done)     // a later event brings the row back
    }

    /// DF-3: 10 minutes of silence after any event but PreToolUse. DF-4: 30 minutes while a tool runs.
    @Test func df3_df4_silenceLimits() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit", "a"), now: at(0))                 // the model thinks
        s.apply(ev("UserPromptSubmit", "b"), now: at(0))
        s.apply(ev("PreToolUse", "b", tool: "Bash"), now: at(1))         // a tool runs
        #expect(s.nextDeadline() == 600)
        s.tick(now: at(599))
        #expect(s.sessions["a"]?.state == .works)
        s.tick(now: at(600))
        #expect(s.sessions["a"]?.state == .unknown)
        #expect(s.sessions["b"]?.state == .works)
        s.tick(now: at(1 + 1800 - 1))
        #expect(s.sessions["b"]?.state == .works)
        s.tick(now: at(1 + 1800))
        #expect(s.sessions["b"]?.state == .unknown)
        let row = RowText.make(s.sessions["b"]!, now: at(1801), timeZone: TimeZone(identifier: "UTC")!)
        #expect(row.state == "no event for 30 min" && row.age.hasPrefix("since "))
        #expect(s.sorted.map(\.id) == ["b", "a"])                       // DF-5: unknown group, newest first
        #expect(s.waitEntriesTotal == 0)                                  // DF-5: no pulse
    }

    /// DF-7: any new event sets the state by the normal rules; AC1.2-19 still holds.
    @Test func df7_newEventEndsUnknown() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit", "a", ts: 10), now: at(0))
        s.tick(now: at(600))
        #expect(s.sessions["a"]?.state == .unknown)
        s.apply(ev("PostToolUse", "a", tool: "Bash", ts: 9), now: at(601))      // older than the last state change
        #expect(s.sessions["a"]?.state == .unknown)
        s.apply(ev("PostToolUse", "a", tool: "Bash", ts: 11), now: at(602))
        #expect(s.sessions["a"]?.state == .works)
        #expect(s.sessions["a"]?.turnStartMono == 602)
        s.tick(now: at(1202))
        s.apply(ev("SubagentStop", "a", agent: "x", ts: 12), now: at(1203))
        #expect(s.sessions["a"]?.state == .works)
        s.tick(now: at(1803))
        s.apply(ev("PermissionRequest", "a", tool: "Bash", ts: 13), now: at(1804))
        s.tick(now: at(1808))
        #expect(s.sessions["a"]?.state == .waits)
        #expect(s.waitEntriesTotal == 1)
        var t = SessionStore()
        t.apply(ev("UserPromptSubmit", "c", ts: 1), now: at(0))
        t.tick(now: at(600))
        t.apply(ev("SessionStart", "c", source: "clear", ts: 2), now: at(601))
        #expect(t.sessions["c"]?.state == .done)
        t.tick(now: at(700))
        t.apply(ev("Stop", "c", ts: 3), now: at(701))
        #expect(t.sessions["c"]?.state == .done)
    }

    @Test func ac1_2_21_sleepAndClockChangeDoNotCount() {
        var s = SessionStore()
        s.apply(ev("Stop", "d"), now: at(0, wall: 1_796_000_000))
        s.apply(ev("UserPromptSubmit", "p"), now: at(0, wall: 1_796_000_000))
        s.apply(ev("PermissionRequest", "p", tool: "Bash"), now: at(1, wall: 1_796_000_001))
        // The Mac sleeps 13 hours: the wall clock moves, the mono clock does not.
        s.tick(now: at(2, wall: 1_796_000_000 + 13 * 3600))
        #expect(s.sessions["d"]?.state == .done)
        #expect(s.sessions["p"]?.state == .works)
        // The system clock moves back by 1 hour.
        s.tick(now: at(3, wall: 1_796_000_000 - 3600))
        #expect(s.sessions["d"]?.state == .done)
        #expect(s.sessions["p"]?.state == .works)
        // Only mono time counts for the wait limit.
        s.tick(now: at(5, wall: 1_796_000_000 - 3600))
        #expect(s.sessions["p"]?.state == .waits)
    }

    // MARK: AC1.2-10, -20, -11, -12, -19

    @Test func ac1_2_20_folderFromFirstEventTitleStays() {
        var s = SessionStore()
        s.apply(ev("SessionStart", source: "startup", cwd: "/Users/x/My Project"), now: at(0))
        #expect(s.sessions["s1"]?.label == "My Project")
        s.apply(ev("UserPromptSubmit", title: "Fix the bug", cwd: "/Users/x/My Project/sub"), now: at(1))
        #expect(s.sessions["s1"]?.folderName == "My Project")
        #expect(s.sessions["s1"]?.title == "Fix the bug")
        s.apply(ev("PreToolUse", tool: "Bash", cwd: "/Users/x/My Project/.claude"), now: at(2))
        #expect(s.sessions["s1"]?.title == "Fix the bug")
        #expect(s.sessions["s1"]?.folderName == "My Project")
        s.apply(ev("UserPromptSubmit", title: "Another title"), now: at(3))
        #expect(s.sessions["s1"]?.title == "Another title")
    }

    @Test func ac1_2_11_interleavedSessionsKeepTheirOwnState() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit", "a"), now: at(0))
        s.apply(ev("UserPromptSubmit", "b"), now: at(0.1))
        s.apply(ev("PermissionRequest", "a", tool: "AskUserQuestion"), now: at(0.2))
        s.apply(ev("PostToolUse", "b", tool: "AskUserQuestion"), now: at(0.3))
        s.apply(ev("Stop", "b"), now: at(0.4))
        #expect(s.sessions["a"]?.state == .waits)
        #expect(s.sessions["b"]?.state == .done)
    }

    @Test func ac1_2_12_nestedProcessDoesNotChangeTheRow() {
        let h = Self.host
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit", h, sid: "A"), now: at(0))
        s.apply(ev("Stop", h, sid: "B"), now: at(1))                         // no SessionStart for B came first
        #expect(s.sessions[h]?.state == .works)
        s.apply(ev("SessionStart", h, sid: "C", source: "startup"), now: at(2))   // a nested `claude` process
        s.apply(ev("UserPromptSubmit", h, sid: "C"), now: at(3))
        s.apply(ev("PermissionRequest", h, sid: "C", tool: "AskUserQuestion"), now: at(4))
        s.apply(ev("Stop", h, sid: "C"), now: at(5))
        s.apply(ev("SessionStart", h, sid: "C", source: "resume"), now: at(6))   // still dropped
        #expect(s.sessions[h]?.state == .works)
        #expect(s.sessions[h]?.sessionID == "A")
        #expect(s.count == 1)
        s.apply(ev("SessionStart", h, sid: "D", source: "resume"), now: at(7))   // a real resume rebinds
        #expect(s.sessions[h]?.sessionID == "D")
        s.apply(ev("Stop", h, sid: "D"), now: at(8))
        #expect(s.sessions[h]?.state == .done)
    }

    @Test func ac1_2_19_oldDuplicateAndUnknownEvents() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit", ts: 10), now: at(0))
        s.apply(ev("Stop", ts: 20), now: at(1))
        s.apply(ev("PreToolUse", tool: "Bash", ts: 15), now: at(2))   // older than the last state change
        #expect(s.sessions["s1"]?.state == .done)

        var a = SessionStore(), b = SessionStore()
        let seq = [ev("UserPromptSubmit", ts: 1), ev("PermissionRequest", tool: "Bash", ts: 2),
                   ev("Notification", note: "permission_prompt", ts: 3), ev("PreToolUse", tool: "AskUserQuestion", ts: 4)]
        for (i, e) in seq.enumerated() {
            a.apply(e, now: at(Double(i)))
            b.apply(e, now: at(Double(i)))
            b.apply(e, now: at(Double(i) + 0.001))   // the same event two times
        }
        #expect(a.sessions["s1"]?.state == b.sessions["s1"]?.state)
        #expect(a.sessions["s1"]?.requests == b.sessions["s1"]?.requests)
        #expect(a.waitEntriesTotal == b.waitEntriesTotal)
        #expect(a.waitEntriesTotal == 1)

        var u = SessionStore()
        u.apply(HookEvent(event: "SomeFutureEvent", key: "z", ts: 1), now: at(0))
        u.apply(HookEvent(event: "SubagentStart", key: "z", ts: 1), now: at(0))
        #expect(u.count == 0)
    }

    @Test func ac1_8_7_keepsThe200NewestRows() {
        var s = SessionStore()
        for i in 0..<250 { s.apply(ev("UserPromptSubmit", "k\(i)"), now: at(Double(i))) }
        #expect(s.count == 200)
        #expect(s.sessions["k49"] == nil)
        #expect(s.sessions["k50"] != nil)
        #expect(s.sessions["k249"] != nil)
    }

    // MARK: AC1.3-10, -11, -13 (store parts of the panel features)

    @Test func ac1_3_10_childSessionShowsStartedBy() {
        let parent = Self.host, child = "local_0b5d1e8a-1111-4222-8333-000000000001"
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit", parent, sid: "P", title: "Hub"), now: at(0))
        s.apply(ev("PostToolUse", parent, sid: "P", tool: "mcp__ccd_session__start_session"), now: at(10))
        s.apply(ev("SessionStart", child, sid: "C", source: "startup"), now: at(10.5))
        #expect(s.sessions[child]?.startedBy == "Hub")
        s.apply(ev("SessionStart", "late", source: "startup"), now: at(12))
        #expect(s.sessions["late"]?.startedBy == nil)
    }

    @Test func ac1_3_11_hideAndClearDone() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit", "a"), now: at(0))
        s.apply(ev("Stop", "b"), now: at(0))
        s.apply(ev("Stop", "c"), now: at(0))
        s.hide("a")
        #expect(s.sessions["a"] == nil)
        s.apply(ev("PreToolUse", "a", tool: "Bash"), now: at(1))
        s.apply(ev("Stop", "a"), now: at(2))
        #expect(s.sessions["a"] == nil)               // only UserPromptSubmit brings it back
        s.apply(ev("UserPromptSubmit", "a"), now: at(3))
        #expect(s.sessions["a"]?.state == .works)
        s.clearDone()
        #expect(s.sessions["b"] == nil && s.sessions["c"] == nil)
        #expect(s.sessions["a"] != nil)
    }

    @Test func ac1_3_13_orderWaitsOldestFirstWorksByTurnStartDoneNewestFirst() {
        var s = SessionStore()
        s.apply(ev("Stop", "d1"), now: at(0))
        s.apply(ev("UserPromptSubmit", "w1"), now: at(1))
        s.apply(ev("PreToolUse", "q1", tool: "AskUserQuestion"), now: at(2))
        s.apply(ev("Stop", "d2"), now: at(3))
        s.apply(ev("UserPromptSubmit", "w2"), now: at(4))
        s.apply(ev("PreToolUse", "q2", tool: "AskUserQuestion"), now: at(5))
        #expect(s.sorted.map(\.id) == ["q1", "q2", "w2", "w1", "d2", "d1"])
        // Events that do not change a state do not change the order.
        s.apply(ev("PreToolUse", "w1", tool: "Read"), now: at(6))
        s.apply(ev("PostToolUse", "w1", tool: "Read"), now: at(7))
        s.apply(ev("SubagentStop", "d1", agent: ""), now: at(8))
        #expect(s.sorted.map(\.id) == ["q1", "q2", "w2", "w1", "d2", "d1"])
    }

    // MARK: The desktop fixture (synthetic, 40 rows, see tools/make-desktop-fixture.py)

    @Test func desktopFixtureReplay() throws {
        let rows = try loadDesktopRows()
        #expect(rows.count == 40)
        let t0 = rows[0].t
        let events = rows.map { ($0.hookEvent, $0.t - t0) }
        let store = replay(events, until: rows.last!.t - t0 + 1)
        let hub = "local_00000000-0000-4000-8000-0000000000a1"
        #expect(store.count == 4)   // the SelfTest row is an unknown event: no row
        #expect(store.sessions[hub]?.state == .works)
        #expect(store.sessions[hub]?.title == "Title of length 36")
        let children = store.sessions.values.filter { $0.id != hub }
        #expect(children.allSatisfy { $0.startedBy == "project" })
        let byState = Dictionary(grouping: children, by: \.state).mapValues(\.count)
        #expect(byState[.waits] == 1)   // AskUserQuestion still open at the end
        #expect(byState[.done] == 2)    // Stop, then SubagentStop with an empty agent type: still done (P5)

        // The parent session: the request that cleared by itself after 2.1 s never shows "waits".
        let hubTrace = trace(events.filter { $0.0.key == hub }, key: hub)
        let waitsAt = hubTrace.filter { $0.1 == .waits }.map(\.0)
        #expect(!waitsAt.contains { $0 > 72.0 && $0 < 74.9 })
        #expect(waitsAt.contains { abs($0 - 16.0) < 0.05 })   // first request: "waits" at 4 s, before the 5.9 s notification
    }

    /// AC1.2-22: the clear times of the PermissionRequest events in the desktop fixture.
    @Test func ac1_2_22_clearTimesOfDesktopRequests() throws {
        let rows = try loadDesktopRows()
        let times = requestClearTimes(rows.map { ($0.hookEvent, $0.t) })
        // Printed for the evidence file; the hub sets the final limit.
        for t in times { print("AC1.2-22 clear-time tool=\(t.tool) cleared=\(t.clearedAfter.map { String(format: "%.2f s", $0) } ?? "never") by=\(t.by)") }
        let selfClears = times.compactMap { t -> Double? in t.by == "PostToolUse" && (t.clearedAfter ?? 99) < 5.9 ? t.clearedAfter : nil }
        #expect(selfClears.allSatisfy { $0 < SessionStore.waitLimit })
    }
}

struct RequestClear { let tool: String; let clearedAfter: Double?; let by: String }

/// For each PermissionRequest: the time until the event that ends it (matching PostToolUse, Stop, ...).
func requestClearTimes(_ events: [(HookEvent, Double)]) -> [RequestClear] {
    var out: [RequestClear] = []
    for (i, (e, t)) in events.enumerated() where e.event == "PermissionRequest" {
        var found: RequestClear?
        for (f, u) in events[(i + 1)...] where f.key == e.key {
            if ["PostToolUse", "PostToolUseFailure", "PermissionDenied"].contains(f.event) && f.tool == e.tool ||
                ["Stop", "StopFailure", "UserPromptSubmit", "SessionEnd"].contains(f.event) {
                found = RequestClear(tool: e.tool ?? "?", clearedAfter: u - t, by: f.event)
                break
            }
        }
        out.append(found ?? RequestClear(tool: e.tool ?? "?", clearedAfter: nil, by: "-"))
    }
    return out
}
