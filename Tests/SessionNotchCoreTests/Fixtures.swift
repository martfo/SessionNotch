import Foundation
import SessionNotchCore

/// The repository root, found from this source file.
let repoRoot: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

/// One row of `Tests/Fixtures/desktop-events.jsonl`: synthetic, made by `tools/make-desktop-fixture.py`. Metadata only.
struct DesktopRow {
    let t: Double
    let event: String
    let host: String
    let sessionID: String
    let tool: String?
    let notificationType: String?
    let source: String?
    let agentType: String?
    let permissionMode: String?
    let hasTitle: Bool
    let titleLength: Int
    let cwd: String
    let payloadKeys: [String]

    var hookEvent: HookEvent {
        HookEvent(event: event, key: host, sessionID: sessionID, cwd: cwd, permissionMode: permissionMode,
                  tool: tool, notificationType: notificationType, source: source, agentType: agentType,
                  title: hasTitle ? "Title of length \(titleLength)" : nil, ts: t)
    }
}

func loadDesktopRows() throws -> [DesktopRow] {
    let url = repoRoot.appendingPathComponent("Tests/Fixtures/desktop-events.jsonl")
    let text = try String(contentsOf: url, encoding: .utf8)
    return try text.split(separator: "\n").map { line in
        let o = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
        return DesktopRow(t: o["t"] as! Double, event: o["hook_event_name"] as! String,
                          host: o["host_session_id"] as! String, sessionID: o["session_id"] as! String,
                          tool: o["tool_name"] as? String, notificationType: o["notification_type"] as? String,
                          source: o["source"] as? String, agentType: o["agent_type"] as? String,
                          permissionMode: o["permission_mode"] as? String,
                          hasTitle: o["has_session_title"] as? Bool ?? false,
                          titleLength: o["session_title_len"] as? Int ?? 0, cwd: o["cwd"] as! String,
                          payloadKeys: o["payload_keys"] as? [String] ?? [])
    }
}

/// A fixed clock for tests: mono and wall move together unless a test moves one alone.
func at(_ mono: Double, wall: Double? = nil) -> Now {
    Now(mono: mono, wall: Date(timeIntervalSince1970: wall ?? (1_796_000_000 + mono)))
}

/// Replays events through the pure reducer with a tick before each event and at the end, like the app.
func replay(_ events: [(HookEvent, Double)], until end: Double? = nil) -> SessionStore {
    var s = SessionStore()
    func runTimers(upTo t: Double) {
        while let d = s.nextDeadline(), d <= t { s.tick(now: at(d)) }
    }
    for (e, mono) in events {
        runTimers(upTo: mono)
        s.apply(e, now: at(mono))
    }
    if let end { runTimers(upTo: end); s.tick(now: at(end)) }
    return s
}

/// Like `replay`, but records the state of `key` after each step (events and timer firings).
func trace(_ events: [(HookEvent, Double)], key: String) -> [(Double, SessionState?)] {
    var s = SessionStore()
    var out: [(Double, SessionState?)] = []
    for (e, mono) in events {
        while let d = s.nextDeadline(), d <= mono { s.tick(now: at(d)); out.append((d, s.sessions[key]?.state)) }
        s.apply(e, now: at(mono))
        out.append((mono, s.sessions[key]?.state))
    }
    return out
}

/// A fixed, made-up UUID for a short test name (up to 6 ASCII characters), so wire tests pass the U2 key check.
/// U("s") == "00000000-0000-4000-8000-730000000000".
func U(_ name: String) -> String {
    let hex = name.utf8.prefix(6).map { String(format: "%02x", $0) }.joined()
    return "00000000-0000-4000-8000-" + hex + String(repeating: "0", count: 12 - hex.count)
}
