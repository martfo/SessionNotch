import Foundation

public enum SocketPaths {
    /// `~/Library/Application Support/SessionNotch`
    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("SessionNotch", isDirectory: true)
    }

    public static let socketName = "events.sock"

    /// The socket path. In a debug build only, the env var `SESSIONNOTCH_SOCKET` overrides it (tests).
    /// A release build ignores the variable (AC1.1-9).
    public static func socketPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        #if DEBUG
        if let p = environment["SESSIONNOTCH_SOCKET"], !p.isEmpty { return p }
        #endif
        return defaultDirectory.appendingPathComponent(socketName).path
    }

    /// True in a build that honours `SESSIONNOTCH_SOCKET`.
    public static var honoursSocketOverride: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// `sockaddr_un.sun_path` holds 104 bytes on macOS, including the final NUL.
    public static let maxPathBytes = 103
}

/// Fills a `sockaddr_un` for `path`. Returns nil when the path is too long.
public func makeUnixAddress(_ path: String) -> sockaddr_un? {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count <= SocketPaths.maxPathBytes else { return nil }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.initializeMemory(as: UInt8.self, repeating: 0)
        raw.copyBytes(from: bytes)
    }
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    return addr
}
