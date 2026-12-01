import Foundation
import Testing
import SessionNotchCore

@Suite struct HookEventTests {
    let secret = "CLIENT-SECRET-TEXT"

    @Test func privacyFilterDropsContentFields() throws {
        let payload: [String: Any] = [
            "hook_event_name": "PreToolUse", "session_id": U("s1"), "cwd": "/tmp/x",
            "permission_mode": "default", "tool_name": "Bash",
            "tool_input": ["command": secret], "prompt": secret, "transcript_path": "/x/\(secret).jsonl",
            "last_assistant_message": secret, "tool_response": secret, "message": secret,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let e = try #require(HookEvent.fromHookPayload(data, environment: ["CLAUDE_CODE_HOST_SESSION_ID": "local_" + U("abc")]))
        #expect(e.event == "PreToolUse")
        #expect(e.tool == "Bash")
        #expect(e.key == "local_" + U("abc"))
        #expect(e.sessionID == U("s1"))
        let line = String(decoding: try e.encodedLine(), as: UTF8.self)
        #expect(!line.contains(secret))
        #expect(line.hasSuffix("\n"))
        #expect(line.filter { $0 == "\n" }.count == 1)
    }

    @Test func sessionStartAndEndCarryDetail() throws {
        let start = try JSONSerialization.data(withJSONObject: ["hook_event_name": "SessionStart", "session_id": U("s"), "source": "resume", "session_title": "My title"])
        let e = try #require(HookEvent.fromHookPayload(start, environment: [:]))
        #expect(e.source == "resume")
        #expect(e.title == "My title")
        #expect(e.key == U("s"))
        let end = try JSONSerialization.data(withJSONObject: ["hook_event_name": "SessionEnd", "session_id": U("s"), "reason": "clear"])
        #expect(HookEvent.fromHookPayload(end, environment: [:])?.reason == "clear")
    }

    @Test func badPayloadsGiveNil() {
        #expect(HookEvent.fromHookPayload(Data("not json".utf8), environment: [:]) == nil)
        #expect(HookEvent.fromHookPayload(Data("[1,2]".utf8), environment: [:]) == nil)
        #expect(HookEvent.fromHookPayload(Data("{\"session_id\":\"00000000-0000-4000-8000-730000000000\"}".utf8), environment: [:]) == nil)
        #expect(HookEvent.fromHookPayload(Data(), environment: [:]) == nil)
    }

    @Test func longFieldsAreCut() throws {
        let long = String(repeating: "a", count: 5000)
        let data = try JSONSerialization.data(withJSONObject: ["hook_event_name": "Stop", "session_id": U("s"), "cwd": long])
        let e = try #require(HookEvent.fromHookPayload(data, environment: [:]))
        #expect(e.cwd?.count == HookEvent.maxCwdLength)
    }

    @Test func roundTripAndDecodeRejects() throws {
        let e = HookEvent(event: "Stop", key: U("s"), cwd: "/a/b", ts: 100)
        var line = try e.encodedLine()
        line.removeLast()
        #expect(HookEvent.decodeLine(line) == e)
        #expect(HookEvent.decodeLine(Data("{}".utf8)) == nil)
        #expect(HookEvent.decodeLine(Data("{\"v\":1,\"event\":\"Stop\",\"key\":\"00000000-0000-4000-8000-730000000000\",\"session_id\":\"00000000-0000-4000-8000-730000000000\",\"ts\":1}".utf8)) == nil)
        #expect(HookEvent.decodeLine(Data("{\"v\":2,\"event\":\"\",\"key\":\"00000000-0000-4000-8000-730000000000\",\"session_id\":\"00000000-0000-4000-8000-730000000000\",\"ts\":1}".utf8)) == nil)
        #expect(HookEvent.decodeLine(Data([0xFF, 0xFE, 0x00])) == nil)
    }
}
