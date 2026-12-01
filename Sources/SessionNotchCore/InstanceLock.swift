import Foundation

/// One running app per data folder (AC1.8-6): an exclusive `flock` on `app.lock` in the 0700 folder.
/// The lock goes with the process, so a crash or SIGKILL frees it. Only the holder may touch the socket file.
public final class InstanceLock {
    public static let fileName = "app.lock"
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    /// Returns the lock, or nil when another process holds it.
    public static func acquire(in dir: URL) throws -> InstanceLock? {
        let path = dir.appendingPathComponent(fileName).path
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let e = errno
            close(fd)
            if e == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EIO)
        }
        _ = fchmod(fd, 0o600)
        return InstanceLock(fd: fd)
    }

    deinit { flock(fd, LOCK_UN); close(fd) }
}
