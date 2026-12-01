import Foundation

/// Sends one line to the socket. Fail-open by design (D5): every failure returns false, nothing throws,
/// and the whole call is bounded by `timeout` (connect plus write).
public enum EventClient {
    @discardableResult
    public static func send(_ line: Data, to path: String, timeout: TimeInterval = 0.04,
                            sendBufferBytes: Int32? = nil) -> Bool {
        guard var addr = makeUnixAddress(path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        if var b = sendBufferBytes { setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &b, socklen_t(MemoryLayout<Int32>.size)) }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        func remainingMs() -> Int32 { Int32(max(0, (deadline - ProcessInfo.processInfo.systemUptime) * 1000)) }

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if rc != 0 {
            guard errno == EINPROGRESS || errno == EAGAIN else { return false }   // ENOENT / ECONNREFUSED: no app
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&pfd, 1, remainingMs()) == 1 else { return false }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 else { return false }
        }

        var offset = 0
        let bytes = [UInt8](line)
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 { offset += n; continue }
            if n < 0 && (errno == EAGAIN || errno == EINTR) {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&pfd, 1, remainingMs()) == 1 else { return false }
                continue
            }
            return false
        }
        return true
    }
}
