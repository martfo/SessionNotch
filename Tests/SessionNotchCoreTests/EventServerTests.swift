import Foundation
import Testing
import SessionNotchCore

/// Collects events from the server thread.
final class Sink: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [HookEvent] = []
    var events: [HookEvent] { lock.lock(); defer { lock.unlock() }; return _events }
    func add(_ e: HookEvent) { lock.lock(); _events.append(e); lock.unlock() }
}

/// A short temp folder (sun_path holds 104 bytes) that is removed at the end.
struct TempDir {
    let path: String
    init() {
        let base = FileManager.default.temporaryDirectory.path
        path = (base as NSString).appendingPathComponent("sn-" + String(UUID().uuidString.prefix(8)))
    }
    var socket: String { (path as NSString).appendingPathComponent("e.sock") }
    func remove() { try? FileManager.default.removeItem(atPath: path) }
}

func waitUntil(_ timeout: TimeInterval = 3, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end { if cond() { return true }; usleep(10_000) }
    return cond()
}

func mode(_ path: String) -> mode_t {
    var st = stat(); lstat(path, &st); return st.st_mode & 0o777
}

/// Raw client: writes bytes and closes. Bypasses EventClient to send malformed data.
func rawSend(_ bytes: Data, to path: String) {
    guard var addr = makeUnixAddress(path) else { return }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(fd) }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    let rc = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard rc == 0 else { return }
    _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
}

@Suite(.serialized) struct EventServerTests {
    @Test func roundTripAndPermissions() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        let sink = Sink()
        let server = EventServer(socketPath: tmp.socket) { sink.add($0) }
        try server.start(); defer { server.stop() }
        #expect(mode(tmp.path) == 0o700)
        #expect(mode(tmp.socket) == 0o600)
        let e = HookEvent(event: "Stop", key: U("s1"), cwd: "/x", ts: 1)
        #expect(EventClient.send(try e.encodedLine(), to: tmp.socket))
        #expect(waitUntil { sink.events.count == 1 })
        #expect(sink.events.first == e)
    }

    @Test func wrongFolderPermissionIsTightened() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        try FileManager.default.createDirectory(atPath: tmp.path, withIntermediateDirectories: true)
        chmod(tmp.path, 0o755)
        #expect(mode(tmp.path) == 0o755)
        let server = EventServer(socketPath: tmp.socket) { _ in }
        try server.start(); defer { server.stop() }
        #expect(mode(tmp.path) == 0o700)
        #expect(mode(tmp.socket) == 0o600)
    }

    @Test func refusesNonSocketAtSocketPath() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        try EventServer.prepareDirectory(tmp.path)
        FileManager.default.createFile(atPath: tmp.socket, contents: Data("x".utf8))
        let server = EventServer(socketPath: tmp.socket) { _ in }
        #expect(throws: EventServerError.socketPathTaken(tmp.socket)) { try server.start() }
        #expect(FileManager.default.fileExists(atPath: tmp.socket))   // the file is not deleted
    }

    @Test func refusesFolderThatIsAFile() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        FileManager.default.createFile(atPath: tmp.path, contents: Data())
        let server = EventServer(socketPath: tmp.socket) { _ in }
        #expect(throws: EventServerError.directoryIsNotADirectory(tmp.path)) { try server.start() }
    }

    @Test func refusesTooLongPath() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        let long = tmp.path + "/" + String(repeating: "x", count: 120)
        let server = EventServer(socketPath: long) { _ in }
        #expect(throws: EventServerError.pathTooLong(long)) { try server.start() }
    }

    @Test func replacesStaleSocketOfOurs() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        let a = EventServer(socketPath: tmp.socket) { _ in }
        try a.start()
        // Simulate a crash: the socket file stays, nobody listens.
        let b = EventServer(socketPath: tmp.socket) { _ in }
        try b.start(); defer { b.stop() }
        #expect(mode(tmp.socket) == 0o600)
        a.stop()   // must not remove b's socket file
        #expect(FileManager.default.fileExists(atPath: tmp.socket))
    }

    @Test func oversizedMessageIsDroppedAndServerSurvives() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        let sink = Sink()
        let server = EventServer(socketPath: tmp.socket, maxLineBytes: 1024) { sink.add($0) }
        try server.start(); defer { server.stop() }
        let big = "{\"v\":1,\"event\":\"Stop\",\"session_id\":\"" + String(repeating: "a", count: 20_000) + "\",\"ts\":1}\n"
        rawSend(Data(big.utf8), to: tmp.socket)
        #expect(waitUntil { server.stats.oversized == 1 })
        #expect(sink.events.isEmpty)
        let ok = HookEvent(event: "Stop", key: U("after"), ts: 1)
        #expect(EventClient.send(try ok.encodedLine(), to: tmp.socket))
        #expect(waitUntil { sink.events.count == 1 })
    }

    @Test func badLinesAreSkippedGoodLinesKept() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        let sink = Sink()
        let server = EventServer(socketPath: tmp.socket) { sink.add($0) }
        try server.start(); defer { server.stop() }
        var payload = Data("not json\n{\"v\":1}\n".utf8)
        payload.append(Data([0xFF, 0x00, 0xFE, 0x0A]))
        payload.append(try HookEvent(event: "Stop", key: U("good"), ts: 1).encodedLine())
        rawSend(payload, to: tmp.socket)
        #expect(waitUntil { sink.events.count == 1 })
        #expect(sink.events.first?.key == U("good"))
        #expect(server.stats.badLines == 3)
    }

    @Test func peerWithOtherUIDIsRejected() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        let sink = Sink()
        let server = EventServer(socketPath: tmp.socket, allowedUID: getuid() &+ 1) { sink.add($0) }
        try server.start(); defer { server.stop() }
        _ = EventClient.send(try HookEvent(event: "Stop", key: U("x"), ts: 1).encodedLine(), to: tmp.socket)
        #expect(waitUntil { server.stats.rejectedPeer == 1 })
        usleep(100_000)
        #expect(sink.events.isEmpty)
        #expect(server.stats.events == 0)
    }

    @Test func idleConnectionTimesOut() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        let sink = Sink()
        let server = EventServer(socketPath: tmp.socket, readTimeout: 0.2, maxConnections: 1) { sink.add($0) }
        try server.start(); defer { server.stop() }
        // Hold one connection open without data; the only slot frees after the read timeout.
        guard var addr = makeUnixAddress(tmp.socket) else { Issue.record("addr"); return }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0); defer { close(fd) }
        _ = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        usleep(400_000)
        #expect(EventClient.send(try HookEvent(event: "Stop", key: U("y"), ts: 1).encodedLine(), to: tmp.socket))
        #expect(waitUntil { sink.events.count == 1 })
    }

    @Test func clientFailsOpenFastWithNoServer() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        let line = try HookEvent(event: "Stop", key: U("s"), ts: 1).encodedLine()
        let start = Date()
        #expect(!EventClient.send(line, to: tmp.socket))                  // folder missing
        try EventServer.prepareDirectory(tmp.path)
        #expect(!EventClient.send(line, to: tmp.socket))                  // folder present, no socket
        let a = EventServer(socketPath: tmp.socket) { _ in }
        try a.start()
        a.stop()                                                          // server stopped
        #expect(!EventClient.send(line, to: tmp.socket))
        #expect(!EventClient.send(line, to: String(repeating: "/x", count: 80)))   // path too long
        #expect(Date().timeIntervalSince(start) < 0.2)
    }

    @Test func stopRemovesSocket() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        let server = EventServer(socketPath: tmp.socket) { _ in }
        try server.start()
        #expect(FileManager.default.fileExists(atPath: tmp.socket))
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: tmp.socket))
    }
}
