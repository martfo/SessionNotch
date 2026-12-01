import Foundation
import Testing
import SessionNotchCore

@Suite struct SnapshotTests {
    func tempURL() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("sn-snap-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent(Snapshot.fileName)
    }

    func sample() -> SessionStore {
        var s = SessionStore()
        s.apply(HookEvent(event: "UserPromptSubmit", key: U("w"), cwd: "/a/works", title: "Working one", ts: 1), now: at(100))
        s.apply(HookEvent(event: "PreToolUse", key: U("q"), cwd: "/a/asks", tool: "AskUserQuestion", ts: 1), now: at(110))
        s.apply(HookEvent(event: "Stop", key: U("d"), cwd: "/a/done", ts: 1), now: at(120))
        s.apply(HookEvent(event: "UserPromptSubmit", key: U("p"), cwd: "/a/pending", ts: 1), now: at(121))
        s.apply(HookEvent(event: "PermissionRequest", key: U("p"), cwd: "/a/pending", tool: "Bash", ts: 2), now: at(122))
        return s
    }

    /// AC1.6-4 (restart keeps rows), AC1.6-5 ("as of", no pulse), AC1.6-1 (Rev 1).
    @Test func ac1_6_4_roundTripKeepsRowsAndMarksAsOf() throws {
        let url = try tempURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = sample()
        try Snapshot.write(store, to: url, now: at(130))
        // Restart after a reboot: the mono clock starts again near 0, 10 minutes of wall time later.
        let later = Now(mono: 5, wall: at(130).wall.addingTimeInterval(600))
        let back = Snapshot.read(from: url, now: later)
        #expect(Set(back.sessions.keys) == [U("w"), U("q"), U("d"), U("p")])
        #expect(back.sessions[U("w")]?.state == .unknown)     // DF-1
        #expect(back.sessions[U("w")]?.title == "Working one")
        #expect(back.sessions[U("q")]?.state == .waits)
        #expect(back.sessions[U("d")]?.state == .done)
        #expect(back.sessions[U("p")]?.state == .waits)   // the pending request passed the wait limit while away
        #expect(back.sessions[U("w")]?.asOf != nil && back.sessions[U("q")]?.asOf != nil)
        #expect(back.sessions[U("d")]?.asOf == nil)
        let row = RowText.make(back.sessions[U("w")]!, now: later, timeZone: TimeZone(identifier: "UTC")!)
        #expect(row.state == "state unknown" && row.age.hasPrefix("since "))   // DF-1
        let q = RowText.make(back.sessions[U("q")]!, now: later, timeZone: TimeZone(identifier: "UTC")!)
        #expect(q.state == "waits for you" && q.age.hasPrefix("as of "))        // DF-2
        #expect(back.workingCount == 0 && back.waitingCount == 2)
        // Ages continue: the "done" row's last event is 10 min 10 s old.
        #expect(RowText.ageText(later.mono - back.sessions[U("d")]!.lastEventMono) == "10 min")
        // The next event of the key clears "as of".
        var b2 = back
        b2.apply(HookEvent(event: "PreToolUse", key: U("w"), tool: "Read", ts: 3), now: Now(mono: 6, wall: later.wall))
        #expect(b2.sessions[U("w")]?.asOf == nil)
    }

    /// AC1.6-4 with D15: a "done" row older than 12 hours is gone after a restart; "waits" stays.
    @Test func ac1_6_4_limitsApplyAfterRestart() throws {
        let url = try tempURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try Snapshot.write(sample(), to: url, now: at(130))
        let back = Snapshot.read(from: url, now: Now(mono: 1, wall: at(130).wall.addingTimeInterval(13 * 3600)))
        #expect(back.sessions[U("d")] == nil)
        #expect(back.sessions[U("q")]?.state == .waits)
        #expect(back.sessions[U("w")] == nil)   // DF-1, DF-5: restored as "unknown", gone after 12 hours like "done"
    }

    /// AC1.6-2 and AC1.6-6: missing, empty, corrupt or unknown version gives an empty list.
    @Test func ac1_6_2_badFilesGiveAnEmptyList() throws {
        let url = try tempURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(Snapshot.read(from: url, now: at(0)).count == 0)
        try Data().write(to: url)
        #expect(Snapshot.read(from: url, now: at(0)).count == 0)
        try Data("{\"format\":1,\"store\":".utf8).write(to: url)
        #expect(Snapshot.read(from: url, now: at(0)).count == 0)
        try Data([0xFF, 0x00, 0x13]).write(to: url)
        #expect(Snapshot.read(from: url, now: at(0)).count == 0)
        try Snapshot.write(sample(), to: url, now: at(130))
        var text = try String(contentsOf: url, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"format\":1", with: "\"format\":99")
        try text.write(to: url, atomically: true, encoding: .utf8)
        #expect(Snapshot.read(from: url, now: at(131)).count == 0)
    }

    /// AC1.6-3, AC1.6-6: mode 0600, excluded from backup, holds a format version, metadata only.
    @Test func ac1_6_3_modeBackupExclusionAndContent() throws {
        let url = try tempURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try Snapshot.write(sample(), to: url, now: at(130))
        var st = stat()
        lstat(url.path, &st)
        #expect(st.st_mode & 0o777 == 0o600)
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let o = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        #expect(o["format"] as? Int == Snapshot.formatVersion)
        let text = try String(contentsOf: url, encoding: .utf8)
        for banned in ["prompt", "tool_input", "tool_response", "transcript", "message"] { #expect(!text.contains(banned)) }
        // No temp file is left in the folder.
        let left = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(left == [Snapshot.fileName])
        // A write replaces the file atomically (same path, new inode).
        let ino1 = st.st_ino
        try Snapshot.write(sample(), to: url, now: at(140))
        lstat(url.path, &st)
        #expect(st.st_ino != ino1)
    }

    /// AC1.6-4: written within 5 s of a change, at most one time per 5 s.
    @Test func ac1_6_4_writeSchedule() {
        var s = SnapshotSchedule()
        #expect(s.changed(at: 10) == 10)        // first change: write now
        s.wrote(at: 10)
        #expect(s.changed(at: 11) == 15)        // next one waits for the 5 s gap
        #expect(s.changed(at: 12) == 15)        // more changes join the same write
        s.wrote(at: 15)
        #expect(s.changed(at: 30) == 30)
        // Property: over a stream of changes, writes are >= 5 s apart and each change is written within 5 s.
        var p = SnapshotSchedule()
        var writes: [Double] = []
        var pendingSince: Double?
        for i in 0..<600 {
            let t = Double(i) * 0.25
            if let d = p.due, d <= t { p.wrote(at: t); writes.append(t); if let ps = pendingSince { #expect(t - ps <= 5.0001) }; pendingSince = nil }
            if i % 3 == 0 { _ = p.changed(at: t); if pendingSince == nil { pendingSince = t } }
        }
        for (a, b) in zip(writes, writes.dropFirst()) { #expect(b - a >= 5 - 1e-9) }
    }

    /// Defect 2026-12-01 (regression): the app is off while a turn ends. The Stop event is lost (fail-open, D5).
    /// After the restart the restored row must not count as a working session for ever.
    /// DF-1 and DF-5 fix it: the restored row is "unknown" and does not count.
    @Test func defect_stopLostWhileAppIsOff() throws {
        let url = try tempURL(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var s = SessionStore()
        s.apply(HookEvent(event: "UserPromptSubmit", key: U("w"), cwd: "/a/works", ts: 1), now: at(100))
        s.apply(HookEvent(event: "PreToolUse", key: U("w"), cwd: "/a/works", tool: "Bash", ts: 2), now: at(104))
        try Snapshot.write(s, to: url, now: at(104))
        // The app is off from 104 to 125. PostToolUse (110) and Stop (121) go nowhere.
        var back = Snapshot.read(from: url, now: at(125))
        #expect(back.sessions[U("w")]?.asOf != nil)
        #expect(back.sessions[U("w")]?.state == .unknown)        // DF-1: at once, not after 30 min
        back.tick(now: at(125 + SessionStore.quietAfter + 60))  // no event for more than 30 min
        #expect(back.sessions[U("w")]?.state == .unknown)
        #expect(back.workingCount == 0)
        // A later event from the session corrects the row at once.
        back.apply(HookEvent(event: "Stop", key: U("w"), cwd: "/a/works", ts: 3), now: at(125 + SessionStore.quietAfter + 61))
        #expect(back.sessions[U("w")]?.state == .done)
        #expect(back.sessions[U("w")]?.asOf == nil)
    }

}
