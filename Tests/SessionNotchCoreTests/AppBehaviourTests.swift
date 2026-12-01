import Foundation
import Testing
import SessionNotchCore

/// F1.8 parts that the core tests can reach. The live checks are in tools/phase1/app-checks.sh.
@Suite(.serialized) struct AppBehaviourTests {
    @Test func ac1_8_6_lockIsExclusiveAndFreedOnRelease() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        try EventServer.prepareDirectory(tmp.path)
        let dir = URL(fileURLWithPath: tmp.path)
        var first = try InstanceLock.acquire(in: dir)
        #expect(first != nil)
        #expect(try InstanceLock.acquire(in: dir) == nil)   // a second start gets no lock
        #expect(mode(tmp.path + "/" + InstanceLock.fileName) == 0o600)
        first = nil
        #expect(try InstanceLock.acquire(in: dir) != nil)   // freed with the holder
    }

    @Test func ac1_8_7_partialLineIsDropped() throws {
        let tmp = TempDir(); defer { tmp.remove() }
        let sink = Sink()
        let server = EventServer(socketPath: tmp.socket) { sink.add($0) }
        try server.start(); defer { server.stop() }
        var line = try HookEvent(event: "Stop", key: "partial", ts: 1).encodedLine()
        line.removeLast()   // no newline: the connection closes mid-line
        rawSend(line, to: tmp.socket)
        #expect(waitUntil { server.stats.partialLines == 1 })
        #expect(sink.events.isEmpty)
        // A complete line after it still arrives.
        #expect(EventClient.send(try HookEvent(event: "Stop", key: U("whole"), ts: 1).encodedLine(), to: tmp.socket))
        #expect(waitUntil { sink.events.count == 1 })
        #expect(sink.events.first?.key == U("whole"))
    }

    /// AC1.8-8 (first half): no network API in the sources. The `lsof` half is in phase1-load.txt.
    @Test func ac1_8_8_noNetworkCodeInSources() throws {
        let banned = ["URLSession", "import Network", "NWConnection", "AF_INET", "CFSocket", "NSStream", "getaddrinfo"]
        let root = repoRoot.appendingPathComponent("Sources")
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".swift") }
        #expect(files.count >= 10)
        for f in files {
            let text = try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
            for b in banned { #expect(!text.contains(b), "\(f) contains \(b)") }
        }
    }

    /// AC1.8-4 (Rev 1), no Dock icon: LSUIElement in Info.plist and the accessory policy in code.
    @Test func ac1_8_4_noDockIcon() throws {
        let plist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: repoRoot.appendingPathComponent("Resources/Info.plist")), format: nil) as! [String: Any]
        #expect(plist["LSUIElement"] as? Bool == true)
        let main = try String(contentsOf: repoRoot.appendingPathComponent("Sources/SessionNotch/main.swift"), encoding: .utf8)
        #expect(main.contains("setActivationPolicy(.accessory)"))
    }
}
