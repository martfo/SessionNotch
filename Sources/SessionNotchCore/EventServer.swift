import Foundation

public enum EventServerError: Error, Equatable {
    case directoryNotOwned(String)
    case directoryIsNotADirectory(String)
    case socketPathTaken(String)
    case pathTooLong(String)
    case system(String, Int32)
}

/// A local Unix socket server (D2). No TCP, no network.
///
/// - The socket folder has mode 0700 and must belong to the current user.
/// - The socket file has mode 0600.
/// - Each connection is checked with `getpeereid`; a peer with another uid is closed unread.
/// - Each connection carries one or more JSON objects, one per line. A line longer than
///   `maxLineBytes` closes the connection. Bad JSON is counted and skipped. Nothing here crashes on input.
public final class EventServer: @unchecked Sendable {
    public struct Stats: Equatable, Sendable {
        public var accepted = 0
        public var rejectedPeer = 0
        public var oversized = 0
        public var badLines = 0
        public var events = 0
        public var partialLines = 0
    }

    public let socketPath: String
    public let maxLineBytes: Int
    /// The uid that may connect. Defaults to the current user. Injectable for the wrong-peer test.
    public let allowedUID: uid_t
    public let readTimeout: TimeInterval
    public let maxConnections: Int

    private let onEvent: @Sendable (HookEvent) -> Void
    private var listenFD: Int32 = -1
    private let lock = NSLock()
    private var _stats = Stats()
    private var running = false
    private let connectionQueue = DispatchQueue(label: "sessionnotch.conn", attributes: .concurrent)
    private let slots: DispatchSemaphore
    private var acceptThread: Thread?
    private var socketInode: ino_t = 0

    public var stats: Stats { lock.lock(); defer { lock.unlock() }; return _stats }

    public init(socketPath: String = SocketPaths.socketPath(), maxLineBytes: Int = 16 * 1024,
                allowedUID: uid_t = getuid(), readTimeout: TimeInterval = 2, maxConnections: Int = 32,
                onEvent: @escaping @Sendable (HookEvent) -> Void) {
        self.socketPath = socketPath
        self.maxLineBytes = maxLineBytes
        self.allowedUID = allowedUID
        self.readTimeout = readTimeout
        self.maxConnections = maxConnections
        self.slots = DispatchSemaphore(value: maxConnections)
        self.onEvent = onEvent
    }

    deinit { stop() }

    // MARK: - Folder and socket file

    /// Creates the socket folder with mode 0700, or tightens an existing folder of ours to 0700.
    /// Refuses a folder that belongs to another user.
    public static func prepareDirectory(_ dir: String) throws {
        var st = stat()
        if lstat(dir, &st) != 0 {
            guard errno == ENOENT else { throw EventServerError.system("lstat \(dir)", errno) }
            let parent = (dir as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            if mkdir(dir, 0o700) != 0 && errno != EEXIST { throw EventServerError.system("mkdir", errno) }
            guard lstat(dir, &st) == 0 else { throw EventServerError.system("lstat", errno) }
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { throw EventServerError.directoryIsNotADirectory(dir) }
        guard st.st_uid == getuid() else { throw EventServerError.directoryNotOwned(dir) }
        if (st.st_mode & 0o777) != 0o700 {
            guard chmod(dir, 0o700) == 0 else { throw EventServerError.system("chmod dir", errno) }
        }
    }

    // MARK: - Start and stop

    public func start() throws {
        guard !running else { return }
        let dir = (socketPath as NSString).deletingLastPathComponent
        try EventServer.prepareDirectory(dir)
        guard var addr = makeUnixAddress(socketPath) else { throw EventServerError.pathTooLong(socketPath) }

        // Remove a stale socket of ours. Refuse anything else at the path.
        var st = stat()
        if lstat(socketPath, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFSOCK, st.st_uid == getuid() else {
                throw EventServerError.socketPathTaken(socketPath)
            }
            unlink(socketPath)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw EventServerError.system("socket", errno) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        // No umask change: umask is process-wide and would race other threads. The folder is 0700, so no other
        // user can reach the socket in the moment before the chmod to 0600.
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else { let e = errno; close(fd); throw EventServerError.system("bind", e) }
        guard chmod(socketPath, 0o600) == 0 else { let e = errno; close(fd); unlink(socketPath); throw EventServerError.system("chmod sock", e) }
        guard listen(fd, 64) == 0 else { let e = errno; close(fd); unlink(socketPath); throw EventServerError.system("listen", e) }

        var bound = stat()
        let inode: ino_t = lstat(socketPath, &bound) == 0 ? bound.st_ino : 0
        lock.lock(); listenFD = fd; running = true; socketInode = inode; lock.unlock()
        let t = Thread { [weak self] in self?.acceptLoop(fd) }
        t.name = "sessionnotch.accept"
        acceptThread = t
        t.start()
    }

    public func stop() {
        lock.lock()
        let fd = listenFD
        let wasRunning = running
        let inode = socketInode
        running = false
        listenFD = -1
        lock.unlock()
        guard wasRunning else { return }
        shutdown(fd, SHUT_RDWR)
        close(fd)
        // Remove the socket file only if it is still the one this server bound (a second instance may have replaced it).
        var st = stat()
        if lstat(socketPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK, st.st_ino == inode { unlink(socketPath) }
    }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    private func bump(_ f: (inout Stats) -> Void) { lock.lock(); f(&_stats); lock.unlock() }

    // MARK: - Connections

    private func acceptLoop(_ fd: Int32) {
        while isRunning {
            // poll with a short timeout, so that stop() ends this loop without relying on close() to wake accept().
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 200)
            if pr <= 0 { continue }
            let c = accept(fd, nil, nil)
            if c < 0 {
                if errno == EINTR { continue }
                if !isRunning { return }
                usleep(10_000)
                continue
            }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(c, &uid, &gid) == 0, uid == allowedUID else {
                bump { $0.rejectedPeer += 1 }
                close(c)
                continue
            }
            bump { $0.accepted += 1 }
            guard slots.wait(timeout: .now()) == .success else { close(c); continue }  // too many: drop
            connectionQueue.async { [self] in
                defer { slots.signal() }
                handle(c)
            }
        }
    }

    private func handle(_ c: Int32) {
        defer { close(c) }
        var on: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: Int(readTimeout), tv_usec: Int32((readTimeout - floor(readTimeout)) * 1_000_000))
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(c, &chunk, chunk.count)
            if n <= 0 { break }   // EOF, timeout or error
            buffer.append(contentsOf: chunk[0..<n])
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                process(Data(line))
            }
            if buffer.count > maxLineBytes {
                bump { $0.oversized += 1 }
                return
            }
        }
        // AC1.8-7: data after the last newline (a connection that closed mid-line) is dropped.
        if !buffer.isEmpty { bump { $0.partialLines += 1 } }
    }

    private func process(_ line: Data) {
        if line.isEmpty { return }
        guard line.count <= maxLineBytes else { bump { $0.oversized += 1 }; return }
        guard let e = HookEvent.decodeLine(line) else { bump { $0.badLines += 1 }; return }
        bump { $0.events += 1 }
        onEvent(e)
    }
}
