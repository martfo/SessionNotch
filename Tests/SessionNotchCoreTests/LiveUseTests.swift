import Foundation
import Testing
import SessionNotchCore

/// Findings from live use on 1 December 2026: U1 (child rows), U2 (probe rows, live socket), U3 (folder label).
@Suite struct LiveUseTests {
    let parent = "local_00000000-0000-4000-8000-0000000000a1"
    let child = "local_00000000-0000-4000-8000-0000000000b1"

    // MARK: U2

    /// The test run never resolves the live socket or the live data folder (test.sh sets a temp home and socket).
    @Test func u2_testRunCannotReachTheLiveApp() throws {
        let live = try #require(ProcessInfo.processInfo.environment["SESSIONNOTCH_TEST_LIVE_DIR"],
                                "run the tests with ./test.sh")
        #expect(!SocketPaths.defaultDirectory.path.hasPrefix(live))
        #expect(!SocketPaths.socketPath().hasPrefix(live))
    }

    @Test func u2_onlyRealSessionKeysPassTheWire() throws {
        let sid = "11111111-2222-4333-8444-555555555555"
        func line(_ key: String, _ s: String) -> Data {
            Data(#"{"v":2,"event":"Stop","key":"\#(key)","session_id":"\#(s)","ts":5}"#.utf8)
        }
        #expect(HookEvent.decodeLine(line(parent, sid)) != nil)                  // desktop session
        #expect(HookEvent.decodeLine(line(sid, sid)) != nil)                     // CLI session: no desktop id
        #expect(HookEvent.decodeLine(line("s", "s")) == nil)                     // the probe seen live
        #expect(HookEvent.decodeLine(line(parent, "s")) == nil)
        #expect(HookEvent.decodeLine(line("cli-1", sid)) == nil)
        #expect(HookEvent.decodeLine(line("local_abc", sid)) == nil)
        #expect(HookEvent.fromHookPayload(Data(#"{"hook_event_name":"Stop","session_id":"s"}"#.utf8),
                                          environment: [:]) == nil)
    }

    @Test func u2_restoreDropsProbeRows() throws {
        var s = SessionStore()
        s.apply(HookEvent(event: "Stop", key: "s", cwd: nil, ts: 1), now: at(0))   // as an older build stored it
        s.apply(HookEvent(event: "Stop", key: parent, sessionID: "11111111-2222-4333-8444-555555555555", ts: 1), now: at(0))
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("sn-u2-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let url = d.appendingPathComponent(Snapshot.fileName)
        try Snapshot.write(s, to: url, now: at(1))
        let back = Snapshot.read(from: url, now: at(2))
        #expect(back.sessions["s"] == nil)
        #expect(back.sessions[parent] != nil)
    }

    // MARK: U3

    @Test func u3_projectFolderIsTheStableLabel() throws {
        let payload = Data(#"{"hook_event_name":"UserPromptSubmit","session_id":"11111111-2222-4333-8444-555555555555","cwd":"/Users/demo/notes/side"}"#.utf8)
        let e = try #require(HookEvent.fromHookPayload(payload, environment: [
            "CLAUDE_CODE_HOST_SESSION_ID": child, "CLAUDE_PROJECT_DIR": "/Users/demo/Code projects/web-app"]))
        #expect(e.project == "/Users/demo/Code projects/web-app")
        var line = try e.encodedLine(); line.removeLast()
        #expect(HookEvent.decodeLine(line)?.project == e.project)

        var s = SessionStore()
        s.apply(e, now: at(0))
        #expect(s.sessions[child]?.folderName == "web-app")
        #expect(s.sessions[child]?.cwd == "/Users/demo/notes/side")                // AC1.2-20 still holds
        s.apply(HookEvent(event: "PreToolUse", key: child, sessionID: e.sessionID, cwd: "/tmp/elsewhere",
                          project: "/Users/demo/other", tool: "Bash", ts: e.ts + 1), now: at(1))
        #expect(s.sessions[child]?.folderName == "web-app")              // set once, never moves

        // An older hook client sends no project: the first cwd is the label until an event brings a project.
        var t = SessionStore()
        t.apply(HookEvent(event: "UserPromptSubmit", key: parent, sessionID: e.sessionID, cwd: "/Users/demo/hub", ts: 1), now: at(0))
        #expect(t.sessions[parent]?.folderName == "hub")
        t.apply(HookEvent(event: "PreToolUse", key: parent, sessionID: e.sessionID, cwd: "/Users/demo/hub/sub",
                          project: "/Users/demo/hub", tool: "Read", ts: 2), now: at(1))
        #expect(t.sessions[parent]?.folderName == "hub")
    }

    // MARK: U1

    @Test func u1_childRowNeverLooksLikeItsParent() {
        let sid = "11111111-2222-4333-8444-555555555555", csid = "11111111-2222-4333-8444-666666666666"
        var s = SessionStore()
        s.apply(HookEvent(event: "UserPromptSubmit", key: parent, sessionID: sid, cwd: "/Users/demo/Hub",
                          title: "Master session", ts: 1), now: at(0))
        s.apply(HookEvent(event: "PostToolUse", key: parent, sessionID: sid, cwd: "/Users/demo/Hub",
                          tool: SessionStore.startSessionTool, ts: 2), now: at(1))
        s.apply(HookEvent(event: "SessionStart", key: child, sessionID: csid, cwd: "/Users/demo/Hub",
                          source: "startup", ts: 3), now: at(1.5))
        s.apply(HookEvent(event: "UserPromptSubmit", key: child, sessionID: csid, cwd: "/Users/demo/Hub", ts: 4), now: at(2))
        s.apply(HookEvent(event: "Stop", key: parent, sessionID: sid, ts: 5), now: at(3))
        let p = RowText.make(s.sessions[parent]!, now: at(4))
        let c = RowText.make(s.sessions[child]!, now: at(4))
        #expect(c.primary == "↳ New session")
        #expect(c.primary != p.primary && c.primary != "Hub")
        #expect(c.secondary == "Hub · …00b1 · started by Master session")
        #expect(c.state == "works" && p.state == "done")
        // The child gets its own title later: it leads, still marked as a child.
        s.apply(HookEvent(event: "UserPromptSubmit", key: child, sessionID: csid, title: "Review the flow", ts: 6), now: at(5))
        let c2 = RowText.make(s.sessions[child]!, now: at(6))
        #expect(c2.primary == "↳ Review the flow")
        #expect(c2.secondary == "Hub · started by Master session")
        // Hide names still hides everything that names a session.
        let h = RowText.make(s.sessions[child]!, now: at(6), hideNames: true)
        #expect(h.primary == nil && h.secondary == nil)
    }
}

/// U4: the made-up test ids that reached the live app.
@Suite struct LiveUseTestIDs {
    @Test func u4_reservedTestPrefix() {
        #expect(HookEvent.isTestID(U("s")))
        #expect(HookEvent.isTestID("local_00000000-0000-4000-8000-0000000000a1"))
        #expect(!HookEvent.isTestID("local_3f2a1b0c-7d6e-4f5a-9b8c-1d2e3f4a5b6c"))
        #expect(!HookEvent.isTestID("9c8b7a6d-0000-4000-8000-000000000000"))
        var s = SessionStore()
        s.apply(HookEvent(event: "Stop", key: U("s"), ts: 1), now: at(0))
        s.apply(HookEvent(event: "Stop", key: "local_3f2a1b0c-7d6e-4f5a-9b8c-1d2e3f4a5b6c",
                          sessionID: "9c8b7a6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d", ts: 1), now: at(0))
        s.removeRows { HookEvent.isTestID($0.id) }
        #expect(s.count == 1)
    }
}

/// U5 (done rows leave the list) and U6 (sessions outside the desktop app).
@Suite struct ListFilterTests {
    let desk = "local_00000000-0000-4000-8000-0000000000c1"
    let desk2 = "local_00000000-0000-4000-8000-0000000000c2"
    let cli = "00000000-0000-4000-8000-0000000000c3"

    func store() -> SessionStore {
        var s = SessionStore()
        s.apply(HookEvent(event: "UserPromptSubmit", key: desk, sessionID: U("d1"), ts: 1), now: at(0))
        s.apply(HookEvent(event: "UserPromptSubmit", key: desk2, sessionID: U("d2"), ts: 1), now: at(0))
        s.apply(HookEvent(event: "UserPromptSubmit", key: cli, ts: 1), now: at(0))
        s.apply(HookEvent(event: "Stop", key: desk2, sessionID: U("d2"), ts: 2), now: at(10))
        return s
    }

    @Test func u5_doneRowShowsForSixtySecondsThenLeaves() {
        let s = store()
        let f = ListFilter()
        #expect(s.visible(now: at(10), filter: f).map(\.id) == [desk, desk2])
        #expect(s.visible(now: at(69.9), filter: f).map(\.id) == [desk, desk2])
        #expect(s.visible(now: at(70), filter: f).map(\.id) == [desk])
        #expect(s.nextVisibilityChange(now: at(10), filter: f) == 70)
        #expect(s.nextVisibilityChange(now: at(70), filter: f) == nil)
        let c = s.counts(now: at(70), filter: f)
        #expect(c.works == 1 && c.done == 0 && c.waits == 0)
        // The row is still in the store: a later event brings it back at once.
        #expect(s.sessions[desk2]?.state == .done)
    }

    @Test func u5_showDoneBringsTheOldViewBack() {
        let s = store()
        let f = ListFilter(showDone: true)
        #expect(s.visible(now: at(1000), filter: f).map(\.id) == [desk, desk2])
        #expect(s.counts(now: at(1000), filter: f).done == 1)
        #expect(s.nextVisibilityChange(now: at(10), filter: f) == nil)
    }

    @Test func u5_unknownStaysVisible() {
        var s = store()
        s.tick(now: at(700))
        #expect(s.sessions[desk]?.state == .unknown)
        #expect(s.visible(now: at(700), filter: ListFilter()).map(\.id) == [desk])
    }

    @Test func u6_sessionsOutsideTheDesktopAppAreHiddenByDefault() {
        let s = store()
        #expect(!s.visible(now: at(10), filter: ListFilter()).contains { $0.id == cli })
        #expect(s.counts(now: at(10), filter: ListFilter()).works == 1)
        let f = ListFilter(showOutsideDesktop: true)
        #expect(s.visible(now: at(10), filter: f).contains { $0.id == cli })
        #expect(s.counts(now: at(10), filter: f).works == 2)
    }
}
