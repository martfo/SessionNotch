import Foundation
import Testing
import SessionNotchCore

// MARK: - Helpers: run the real hook binary, and raw socket servers

enum StdinMode { case data(Data), openNoData }

struct HookRun { let status: Int32; let out: Data; let err: Data; let seconds: Double }

func hookBinary(release: Bool = false) -> String? {
    let k = release ? "SESSIONNOTCH_TEST_RELEASE_HOOK" : "SESSIONNOTCH_TEST_HOOK"
    guard let p = ProcessInfo.processInfo.environment[k], FileManager.default.isExecutableFile(atPath: p) else { return nil }
    return p
}

func runHook(_ binary: String, stdin: StdinMode, env: [String: String], cwd: String? = nil) throws -> HookRun {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: binary)
    p.environment = env
    if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
    let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
    p.standardInput = inPipe
    p.standardOutput = outPipe
    p.standardError = errPipe
    let t0 = ProcessInfo.processInfo.systemUptime
    try p.run()
    if case .data(let d) = stdin {
        try? inPipe.fileHandleForWriting.write(contentsOf: d)
        try? inPipe.fileHandleForWriting.close()
    }
    p.waitUntilExit()
    let t1 = ProcessInfo.processInfo.systemUptime
    if case .openNoData = stdin { try? inPipe.fileHandleForWriting.close() }
    let out = outPipe.fileHandleForReading.readDataToEndOfFile()
    let err = errPipe.fileHandleForReading.readDataToEndOfFile()
    return HookRun(status: p.terminationStatus, out: out, err: err, seconds: t1 - t0)
}

/// A raw Unix socket server for the failure cases. It never uses EventServer, so it sees the raw wire bytes.
final class RawServer: @unchecked Sendable {
    enum Mode { case capture, closeAtOnce, neverRead, neverAccept }
    let path: String
    let mode: Mode
    private var fd: Int32 = -1
    private var running = true
    private let lock = NSLock()
    private var _bytes = Data()
    private var held: [Int32] = []
    var bytes: Data { lock.lock(); defer { lock.unlock() }; return _bytes }

    init(path: String, mode: Mode) throws {
        self.path = path
        self.mode = mode
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard var addr = makeUnixAddress(path) else { throw POSIXError(.ENAMETOOLONG) }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0, listen(fd, mode == .neverAccept ? 1 : 64) == 0 else { throw POSIXError(.EADDRINUSE) }
        if mode != .neverAccept { Thread { [self] in loop() }.start() }
    }

    private func loop() {
        while lock.withLock({ running }) {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, 50) <= 0 { continue }
            let c = accept(fd, nil, nil)
            if c < 0 { continue }
            switch mode {
            case .capture:
                var buf = [UInt8](repeating: 0, count: 65536)
                var tv = timeval(tv_sec: 1, tv_usec: 0)
                setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                while true {
                    let n = read(c, &buf, buf.count)
                    if n <= 0 { break }
                    lock.withLock { _bytes.append(contentsOf: buf[0..<n]) }
                }
                close(c)
            case .closeAtOnce:
                close(c)
            case .neverRead:
                lock.withLock {
                    held.append(c)
                    if held.count > 40 { close(held.removeFirst()) }
                }
            case .neverAccept:
                close(c)
            }
        }
    }

    func stop() {
        lock.withLock { running = false; held.forEach { close($0) }; held = [] }
        close(fd)
        unlink(path)
    }
}

/// A payload with every key of every desktop fixture row, each non-allowed key holding a unique marker (AC1.1-6).
func markerPayload(event: String, keys: [String], extraUnknown: Bool) -> (Data, [String]) {
    let allowed: Set<String> = ["hook_event_name", "session_id", "cwd", "permission_mode", "tool_name",
                                "notification_type", "source", "reason", "agent_type", "session_title"]
    var markers: [String] = []
    func marker(_ k: String) -> String { let m = "MARK\(markers.count)X\(k.count)Q"; markers.append(m); return m }
    var obj: [String: Any] = ["hook_event_name": event, "session_id": "0f0e0d0c-0b0a-4909-8807-060504030201",
                              "cwd": "/Users/demo/proj", "permission_mode": "default"]
    for k in keys where !allowed.contains(k) {
        switch k {
        case "tool_input", "tool_response", "background_tasks", "session_crons":
            obj[k] = ["command": marker(k), "nested": ["deep": [marker(k), ["x": marker(k)]]]]
        case "permission_suggestions":
            obj[k] = [["type": "addRules", "rules": [["toolName": marker(k), "ruleContent": marker(k)]]]]
        case "duration_ms":
            obj[k] = 1234   // a number: no marker possible; the key must still not appear
        default:
            obj[k] = marker(k)
        }
    }
    for k in keys where allowed.contains(k) && obj[k] == nil {
        switch k {
        case "tool_name": obj[k] = "Bash"
        case "notification_type": obj[k] = "permission_prompt"
        case "source": obj[k] = "startup"
        case "reason": obj[k] = "other"
        case "agent_type": obj[k] = ""
        case "session_title": obj[k] = "A title"
        default: break
        }
    }
    if extraUnknown {
        obj["future_field"] = marker("future_field")
        obj["future_object"] = ["a": marker("future_object"), "b": [1, 2, marker("future_object")]]
        obj["prompt"] = marker("prompt")
        obj["message"] = marker("message")
        obj["last_assistant_message"] = marker("last_assistant_message")
        obj["transcript_path"] = "/Users/x/.claude/projects/" + marker("transcript_path") + ".jsonl"
        obj["agent_transcript_path"] = marker("agent_transcript_path")
        obj["scratchpad_dir"] = marker("scratchpad_dir")
        // An allowed key with a non-string value must be dropped, not stringified.
        obj["session_title"] = ["x": marker("session_title_obj")]
    }
    return (try! JSONSerialization.data(withJSONObject: obj), markers)
}

func percentile(_ xs: [Double], _ p: Double) -> Double {
    let s = xs.sorted()
    return s[min(s.count - 1, Int((Double(s.count) * p).rounded(.up)) - 1)]
}

// MARK: - Tests

@Suite(.serialized) struct HookClientTests {
    let host = "local_a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c19"

    /// AC1.1-6, AC1.1-2: every key set of the synthetic desktop rows, plus unknown and nested keys. In-process filter.
    @Test func ac1_1_6_noMarkerPassesTheFilter() throws {
        let rows = try loadDesktopRows()
        for (i, r) in rows.enumerated() {
            let (data, markers) = markerPayload(event: r.event == "SelfTest" ? "Stop" : r.event,
                                                keys: r.payloadKeys, extraUnknown: i % 2 == 0)
            let e = try #require(HookEvent.fromHookPayload(data, environment: ["CLAUDE_CODE_HOST_SESSION_ID": host]))
            let line = String(decoding: try e.encodedLine(), as: UTF8.self)
            for m in markers { #expect(!line.contains(m), "row \(i) marker \(m)") }
            #expect(!line.contains("duration_ms") && !line.contains("tool_use_id") && !line.contains("prompt_id"))
        }
    }

    /// AC1.1-6 with the real binary: no marker on the wire and no file written.
    @Test func ac1_1_6_noMarkerOnTheWireOrInAFile() throws {
        let bin = try #require(hookBinary())
        let tmp = TempDir(); defer { tmp.remove() }
        try FileManager.default.createDirectory(atPath: tmp.path, withIntermediateDirectories: true)
        let work = tmp.path + "/w"
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        let server = try RawServer(path: tmp.socket, mode: .capture); defer { server.stop() }
        let rows = try loadDesktopRows()
        var all: [String] = []
        let keySets = Set(rows.map { $0.event + "|" + $0.payloadKeys.joined(separator: ",") })
        for ks in keySets.sorted() {
            let parts = ks.split(separator: "|", maxSplits: 1).map(String.init)
            let event = parts[0] == "SelfTest" ? "Stop" : parts[0]
            let (data, markers) = markerPayload(event: event, keys: parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : [], extraUnknown: true)
            all += markers
            let r = try runHook(bin, stdin: .data(data),
                                env: ["SESSIONNOTCH_SOCKET": tmp.socket, "CLAUDE_CODE_HOST_SESSION_ID": host,
                                      "TMPDIR": work, "HOME": work], cwd: work)
            #expect(r.status == 0 && r.out.isEmpty && r.err.isEmpty)
        }
        #expect(waitUntil { server.bytes.split(separator: 0x0A).count == keySets.count })
        let wire = String(decoding: server.bytes, as: UTF8.self)
        for m in all { #expect(!wire.contains(m), "marker \(m) on the wire") }
        // Every wire line holds only the AC1.1-1 keys, plus the D20 and D21 booleans (never text).
        let allowedWire: Set<String> = ["v", "event", "key", "session_id", "cwd", "permission_mode", "tool",
                                        "notification_type", "source", "reason", "agent_type", "title", "ts",
                                        "question", "text_question"]
        for line in server.bytes.split(separator: 0x0A) {
            let o = try JSONSerialization.jsonObject(with: Data(line)) as! [String: Any]
            #expect(Set(o.keys).isSubset(of: allowedWire), "\(o.keys)")
            for k in ["question", "text_question"] where o[k] != nil {
                #expect(o[k] is Bool && (o[k] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } == true, "\(k)")
            }
            if o["text_question"] != nil { #expect(o["event"] as? String == "Stop") }
        }
        let files = try FileManager.default.subpathsOfDirectory(atPath: work)
        #expect(files.isEmpty, "the hook wrote \(files)")
    }

    /// AC1.1-7: fixed sets, lengths and control characters, on send and on receive.
    @Test func ac1_1_7_fixedSetsAndLimits() throws {
        let raw: [String: Any] = [
            "hook_event_name": "Notification", "session_id": U("s-1"), "cwd": "/a/b\u{0007}c",
            "permission_mode": "superMode", "notification_type": "mystery", "tool_name": String(repeating: "t", count: 500),
            "agent_type": String(repeating: "a", count: 300), "session_title": "Line1\nLine2\u{001B}[31m" + String(repeating: "x", count: 200),
        ]
        let e = try #require(HookEvent.fromHookPayload(try JSONSerialization.data(withJSONObject: raw), environment: [:]))
        #expect(e.permissionMode == nil)
        #expect(e.notificationType == nil)
        #expect(e.tool?.count == 200)
        #expect(e.agentType?.count == 200)
        #expect(e.title?.count == 120)
        #expect(e.title?.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } == false)
        #expect(e.cwd == "/a/bc")
        let src = try JSONSerialization.data(withJSONObject: ["hook_event_name": "SessionStart", "session_id": U("s"), "source": "weird"])
        #expect(HookEvent.fromHookPayload(src, environment: [:])?.source == nil)
        #expect(HookEvent.fromHookPayload(try JSONSerialization.data(withJSONObject: ["hook_event_name": "Unknown", "session_id": U("s")]), environment: [:]) == nil)
        // Receive side: the app applies the same checks and drops unknown keys.
        let line = #"{"v":2,"event":"PreToolUse","key":"00000000-0000-4000-8000-6b0000000000","session_id":"00000000-0000-4000-8000-6b0000000000","ts":5,"permission_mode":"bad","tool":"Bash","prompt":"SECRET","extra":{"a":"SECRET"},"title":"a\u0000b"}"#
        let d = try #require(HookEvent.decodeLine(Data(line.utf8)))
        #expect(d.permissionMode == nil)
        #expect(d.title == "ab")
        #expect(!String(decoding: try d.encodedLine(), as: UTF8.self).contains("SECRET"))
        #expect(HookEvent.decodeLine(Data(#"{"v":2,"event":"Bogus","key":"00000000-0000-4000-8000-6b0000000000","session_id":"00000000-0000-4000-8000-6b0000000000","ts":5}"#.utf8)) == nil)
        #expect(HookEvent.decodeLine(Data(#"{"v":2,"event":"Stop","key":"k/../x","session_id":"00000000-0000-4000-8000-6b0000000000","ts":5}"#.utf8)) == nil)
    }

    /// AC1.1-4: not JSON, or more than 1 MB: exit 0, no output, nothing sent.
    @Test func ac1_1_4_badOrHugeInput() throws {
        let bin = try #require(hookBinary())
        let tmp = TempDir(); defer { tmp.remove() }
        try FileManager.default.createDirectory(atPath: tmp.path, withIntermediateDirectories: true)
        let server = try RawServer(path: tmp.socket, mode: .capture); defer { server.stop() }
        let huge = try JSONSerialization.data(withJSONObject: ["hook_event_name": "PostToolUse", "session_id": U("s"),
                                                               "tool_response": String(repeating: "z", count: 1_100_000)])
        for input in [Data("not json".utf8), Data([0xFF, 0xFE]), Data("[1,2]".utf8), huge, Data()] {
            let r = try runHook(bin, stdin: .data(input), env: ["SESSIONNOTCH_SOCKET": tmp.socket])
            #expect(r.status == 0 && r.out.isEmpty && r.err.isEmpty)
        }
        usleep(200_000)
        #expect(server.bytes.isEmpty)
    }

    /// AC1.1-9: a socket path longer than 103 bytes: exit 0, nothing sent. Release build ignores the override.
    @Test func ac1_1_9_longPathAndReleaseIgnoresOverride() throws {
        let bin = try #require(hookBinary())
        let payload = Data(#"{"hook_event_name":"Stop","session_id":"00000000-0000-4000-8000-730000000000"}"#.utf8)
        let long = "/tmp/" + String(repeating: "p", count: 120) + "/e.sock"
        let r = try runHook(bin, stdin: .data(payload), env: ["SESSIONNOTCH_SOCKET": long])
        #expect(r.status == 0 && r.out.isEmpty && r.err.isEmpty)
        #expect(makeUnixAddress(long) == nil)

        let rel = try #require(hookBinary(release: true))
        let tmp = TempDir(); defer { tmp.remove() }
        try FileManager.default.createDirectory(atPath: tmp.path, withIntermediateDirectories: true)
        let server = try RawServer(path: tmp.socket, mode: .capture); defer { server.stop() }
        // U2: the release hook resolves the default socket from the home folder, so give it a temp home.
        let r2 = try runHook(rel, stdin: .data(payload), env: ["SESSIONNOTCH_SOCKET": tmp.socket,
                                                               "HOME": tmp.path, "CFFIXED_USER_HOME": tmp.path])
        #expect(r2.status == 0 && r2.out.isEmpty && r2.err.isEmpty)
        usleep(200_000)
        #expect(server.bytes.isEmpty, "the release hook used SESSIONNOTCH_SOCKET")
        // The debug build does use it (control).
        let r3 = try runHook(bin, stdin: .data(payload), env: ["SESSIONNOTCH_SOCKET": tmp.socket])
        #expect(r3.status == 0)
        #expect(waitUntil { !server.bytes.isEmpty })
    }

    /// D20, U9-2: the real hook binary sends only the question boolean for a wrap-up call; the text never leaves.
    @Test func u9_realHookSendsNoQuestionText() throws {
        let bin = try #require(hookBinary())
        let marker = "ASK-TEXT-MARKER-91c4"
        let tmp = TempDir(); defer { tmp.remove() }
        try FileManager.default.createDirectory(atPath: tmp.path, withIntermediateDirectories: true)
        let server = try RawServer(path: tmp.socket, mode: .capture); defer { server.stop() }
        let payload = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "PreToolUse", "session_id": U("q9"), "cwd": "/Users/demo/p",
            "tool_name": HookEvent.wrapUpTool, "transcript_path": "/x/\(marker).jsonl",
            "tool_input": ["ask": "Can I \(marker)?", "recap": marker, "actions": [["label": marker]]]])
        let r = try runHook(bin, stdin: .data(payload), env: ["SESSIONNOTCH_SOCKET": tmp.socket,
                                                              "CLAUDE_CODE_HOST_SESSION_ID": "local_" + U("q9")])
        #expect(r.status == 0 && r.out.isEmpty && r.err.isEmpty)
        #expect(waitUntil { !server.bytes.isEmpty })
        let wire = String(decoding: server.bytes, as: UTF8.self)
        #expect(!wire.contains(marker) && !wire.contains("Can I"))
        #expect(wire.contains(#""question":true"#))
    }

    /// The send timeout holds when the socket buffer is full (in-process, tiny send buffer, never-read peer).
    @Test func ac1_1_8_sendIsBoundedWhenTheBufferIsFull() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        try FileManager.default.createDirectory(atPath: tmp.path, withIntermediateDirectories: true)
        let server = try RawServer(path: tmp.socket, mode: .neverRead); defer { server.stop() }
        let big = Data(repeating: 0x41, count: 4 * 1024 * 1024)
        let t0 = ProcessInfo.processInfo.systemUptime
        let ok = EventClient.send(big, to: tmp.socket, timeout: 0.04, sendBufferBytes: 1024)
        let dt = ProcessInfo.processInfo.systemUptime - t0
        #expect(!ok)
        #expect(dt < 0.1, "send took \(dt) s")
    }

    /// AC1.1-8, -3, -5: 200 runs after one warm-up per failure case; exit 0, no output, p95 <= 50 ms, max <= 500 ms.
    @Test func ac1_1_8_failureCasesAreFastAndSilent() throws {
        let bin = try #require(hookBinary())
        let runs = Int(ProcessInfo.processInfo.environment["SESSIONNOTCH_TIMING_RUNS"] ?? "") ?? 200
        let tmp = TempDir(); defer { tmp.remove() }
        try FileManager.default.createDirectory(atPath: tmp.path, withIntermediateDirectories: true)
        let (payload, _) = markerPayload(event: "PreToolUse",
                                         keys: ["cwd", "tool_name", "tool_input", "transcript_path", "prompt_id"],
                                         extraUnknown: false)
        var report: [String] = []
        let cases = ["app off", "stale socket", "listener never accepts", "listener closes during the write",
                     "stdin open with no data", "full socket buffer (accepts, never reads)"]
        for (ci, name) in cases.enumerated() {
            let sock = tmp.path + "/c\(ci).sock"
            var server: RawServer?
            switch ci {
            case 1:   // a socket file with no listener
                let fd = socket(AF_UNIX, SOCK_STREAM, 0)
                var addr = makeUnixAddress(sock)!
                _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
                close(fd)
            case 2: server = try RawServer(path: sock, mode: .neverAccept)
            case 3: server = try RawServer(path: sock, mode: .closeAtOnce)
            case 5: server = try RawServer(path: sock, mode: .neverRead)
            default: break
            }
            defer { server?.stop() }
            let env = ["SESSIONNOTCH_SOCKET": sock, "CLAUDE_CODE_HOST_SESSION_ID": host]
            let stdin: StdinMode = ci == 4 ? .openNoData : .data(payload)
            _ = try runHook(bin, stdin: stdin, env: env)   // warm-up
            var times: [Double] = []
            var bad = 0
            for _ in 0..<runs {
                let r = try runHook(bin, stdin: stdin, env: env)
                if r.status != 0 || !r.out.isEmpty || !r.err.isEmpty { bad += 1 }
                times.append(r.seconds)
            }
            let p95 = percentile(times, 0.95), mx = times.max()!, mean = times.reduce(0, +) / Double(times.count)
            report.append(String(format: "AC1.1-8 case=%@ runs=%d bad=%d mean=%.1fms p95=%.1fms max=%.1fms",
                                 name, runs, bad, mean * 1000, p95 * 1000, mx * 1000))
            #expect(bad == 0, "\(name)")
            #expect(p95 <= 0.050, "\(name) p95 \(p95)")
            #expect(mx <= 0.500, "\(name) max \(mx)")
        }
        for l in report { print(l) }
    }
}
