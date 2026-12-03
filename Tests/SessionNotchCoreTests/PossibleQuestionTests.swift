import Foundation
import Testing
import SessionNotchCore

/// D21 (U10): a question in plain text at the end of a turn. Made-up strings in this file only.
@Suite struct PossibleQuestionTests {
    let wall = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ t: TimeInterval) -> Now { Now(mono: t, wall: wall.addingTimeInterval(t)) }
    let key = "local_" + U("pq")

    func ev(_ name: String, tool: String? = nil, q: Bool? = nil, tq: Bool? = nil) -> HookEvent {
        HookEvent(event: name, key: key, sessionID: U("pq"), cwd: "/tmp/demo", tool: tool, question: q, textQuestion: tq, ts: 1)
    }

    @Test func u10_1_theQuestionMarkRule() {
        #expect(HookEvent.endsWithQuestion("Which colour do you like?"))
        #expect(HookEvent.endsWithQuestion("Shall I go on?  \n"))
        #expect(HookEvent.endsWithQuestion("**Shall I go on?**"))
        #expect(HookEvent.endsWithQuestion("Shall I use `swift build?`"))
        #expect(HookEvent.endsWithQuestion("(shall I?)"))
        #expect(HookEvent.endsWithQuestion("She asked \"why?\""))
        #expect(HookEvent.endsWithQuestion("_ok?_"))
        #expect(HookEvent.endsWithQuestion("続けますか？"))
        #expect(!HookEvent.endsWithQuestion("Done."))
        #expect(!HookEvent.endsWithQuestion("Is it done? Yes, it is."))     // a question in the middle (U10-6)
        #expect(!HookEvent.endsWithQuestion(""))
        #expect(!HookEvent.endsWithQuestion("  ** `` "))
        #expect(!HookEvent.endsWithQuestion("Why?!"))
    }

    @Test func u10_1_theHookReadsOnlyThatFieldOnStop() {
        func payload(_ event: String, _ msg: Any?) -> Data {
            var o: [String: Any] = ["hook_event_name": event, "session_id": U("pq"), "cwd": "/tmp/demo"]
            if let msg { o["last_assistant_message"] = msg }
            return try! JSONSerialization.data(withJSONObject: o)
        }
        #expect(HookEvent.fromHookPayload(payload("Stop", "Ready to go on?"), environment: [:])?.textQuestion == true)
        #expect(HookEvent.fromHookPayload(payload("Stop", "All done."), environment: [:])?.textQuestion == false)
        #expect(HookEvent.fromHookPayload(payload("Stop", nil), environment: [:])?.textQuestion == false)
        #expect(HookEvent.fromHookPayload(payload("Stop", 42), environment: [:])?.textQuestion == false)
        #expect(HookEvent.fromHookPayload(payload("StopFailure", "Ready?"), environment: [:])?.textQuestion == nil)
        #expect(HookEvent.fromHookPayload(payload("SubagentStop", "Ready?"), environment: [:])?.textQuestion == nil)
    }

    @Test func u10_2_theWireHoldsOnlyTheBoolean() throws {
        var o: [String: Any] = ["hook_event_name": "Stop", "session_id": U("pq"), "cwd": "/tmp/demo"]
        o["last_assistant_message"] = "Unique marker text zq9 ready?"
        let e = HookEvent.fromHookPayload(try JSONSerialization.data(withJSONObject: o), environment: [:])!
        let line = String(decoding: try e.encodedLine(), as: UTF8.self)
        #expect(line.contains("\"text_question\":true"))
        #expect(!line.contains("zq9") && !line.contains("marker") && !line.contains("last_assistant"))
        // The receiver drops the flag on any event but Stop.
        #expect(ev("PreToolUse", tool: "Bash", tq: true).sanitized()?.textQuestion == nil)
        #expect(ev("StopFailure", tq: true).sanitized()?.textQuestion == nil)
        #expect(ev("Stop", tq: true).sanitized()?.textQuestion == true)
    }

    @Test func u10_3_aPossibleQuestionWaits() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("Stop", tq: true), now: at(5))
        let row = s.sessions[key]!
        #expect(row.state == .waits && row.possibleQuestion == true && row.waitEntries == 1)
        #expect(RowText.make(row, now: at(10)).state == "possible question")
        #expect(WaitWatch.waitStart(row) == 5)                       // alerts and colours as a wait (W-1, W-3)
        #expect(s.counts(now: at(10), filter: ListFilter()).waits == 1)
        // No question mark: done.
        s.apply(ev("UserPromptSubmit"), now: at(20))
        s.apply(ev("Stop", tq: false), now: at(25))
        #expect(s.sessions[key]!.state == .done && s.sessions[key]!.possibleQuestion == nil)
    }

    @Test func u10_3_aWrapUpQuestionWins() {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("PreToolUse", tool: HookEvent.wrapUpTool, q: true), now: at(1))
        s.apply(ev("PostToolUse", tool: HookEvent.wrapUpTool, q: true), now: at(2))
        s.apply(ev("Stop", tq: true), now: at(3))
        let row = s.sessions[key]!
        #expect(row.state == .waits && row.questionWaiting == true && row.possibleQuestion == nil)
        #expect(RowText.make(row, now: at(4)).state == "question for you")
    }

    @Test func u10_4_endsAtTheNextTurnOrTool() {
        for next in ["UserPromptSubmit", "PreToolUse", "PostToolUse"] {
            var s = SessionStore()
            s.apply(ev("UserPromptSubmit"), now: at(0))
            s.apply(ev("Stop", tq: true), now: at(1))
            s.apply(ev(next, tool: next == "UserPromptSubmit" ? nil : "Bash"), now: at(2))
            #expect(s.sessions[key]!.possibleQuestion == nil && s.sessions[key]!.state == .works, "\(next)")
        }
        // StopFailure is not a question, and the flag does not pass into a later turn.
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("Stop", tq: true), now: at(1))
        s.apply(ev("UserPromptSubmit"), now: at(2))
        s.apply(ev("StopFailure", tq: true), now: at(3))
        #expect(s.sessions[key]!.state == .done && s.sessions[key]!.possibleQuestion == nil)
    }

    @Test func u10_5_theSwitch() {
        var s = SessionStore()
        s.setPossibleQuestionAsWait(false, now: at(0))
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("Stop", tq: true), now: at(1))
        #expect(s.sessions[key]!.state == .done && s.sessions[key]!.possibleQuestion == true)
        #expect(RowText.make(s.sessions[key]!, now: at(2)).state == "done")
        // On: the row waits at once, without a new wait entry (no pulse). Off again: done.
        let c1 = s.setPossibleQuestionAsWait(true, now: at(10))
        #expect(c1)
        #expect(s.sessions[key]!.state == .waits && s.sessions[key]!.waitEntries == 0)
        let c2 = s.setPossibleQuestionAsWait(false, now: at(20))
        #expect(c2)
        #expect(s.sessions[key]!.state == .done)
        let c3 = s.setPossibleQuestionAsWait(false, now: at(30))
        #expect(!c3)
    }

    @Test func u10_5_settingDefaultsAndRead() {
        #expect(WaitSettings.defaults.possibleQuestionAsWait)
        let off = WaitSettings.read(alertOn: nil, alertAfterMin: nil, sound: nil, notification: nil, longWaitAfterMin: nil,
                                    shortcutOn: nil, possibleQuestionAsWait: false)
        #expect(!off.possibleQuestionAsWait)
    }

    @Test func u10_2_theSnapshotHoldsOnlyTheBoolean() throws {
        var s = SessionStore()
        s.apply(ev("UserPromptSubmit"), now: at(0))
        s.apply(ev("Stop", tq: true), now: at(1))
        let json = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        #expect(json.contains("\"possibleQuestion\":true"))
        #expect(!json.contains("possibleQuestionAsWait"))       // the switch is not in the snapshot
    }
}
