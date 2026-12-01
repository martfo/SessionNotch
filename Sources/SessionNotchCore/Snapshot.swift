import Foundation

/// The saved list (D13, F1.6). Metadata only: the store holds no field outside AC1.1-1 plus derived states and times.
public enum Snapshot {
    public static let formatVersion = 1
    public static let fileName = "snapshot.json"
    /// At most one write per this interval; a change is on disk within this interval (AC1.6-4).
    public static let minInterval: TimeInterval = 5

    struct File: Codable {
        var format: Int
        var savedWall: Double
        var savedMono: Double
        var store: SessionStore
    }

    /// Writes the store with a temp file and an atomic rename, mode 0600, excluded from backup (AC1.6-3, -4, -6).
    public static func write(_ store: SessionStore, to url: URL, now: Now) throws {
        let file = File(format: formatVersion, savedWall: now.wall.timeIntervalSince1970, savedMono: now.mono, store: store)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data = try enc.encode(file)
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var ok = fchmod(fd, 0o600) == 0
        ok = ok && data.withUnsafeBytes { raw -> Bool in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
        ok = ok && fsync(fd) == 0
        close(fd)
        guard ok, rename(tmp.path, url.path) == 0 else {
            unlink(tmp.path)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var u = url
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? u.setResourceValues(rv)
    }

    /// Reads the store. A missing, empty or corrupt file, or an unknown format version, gives an empty store
    /// (AC1.6-2, -6). Restored rows are rebased to this boot and marked "as of" (AC1.6-5).
    public static func read(from url: URL, now: Now) -> SessionStore {
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.format == formatVersion, file.savedWall.isFinite, file.savedMono.isFinite else {
            return SessionStore()
        }
        var store = file.store
        store.restore(savedMono: file.savedMono, savedWall: Date(timeIntervalSince1970: file.savedWall), now: now)
        return store
    }
}

/// When to write the snapshot: within `minInterval` of a change, and at most once per `minInterval` (AC1.6-4).
public struct SnapshotSchedule: Sendable {
    public private(set) var lastWrite: TimeInterval?
    public private(set) var due: TimeInterval?
    public init() {}

    /// Marks a change at `now`. Returns the time at which the write is due.
    public mutating func changed(at now: TimeInterval) -> TimeInterval {
        if let due { return due }
        let t = max(now, (lastWrite ?? -.infinity) + Snapshot.minInterval)
        due = t
        return t
    }

    public mutating func wrote(at now: TimeInterval) {
        lastWrite = now
        due = nil
    }
}
