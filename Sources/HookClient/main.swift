// sessionnotch-hook: the Claude Code hook command.
//
// Reads one hook payload (JSON) on stdin, keeps metadata only (HookEvent.fromHookPayload), and sends it as one
// line to the SessionNotch socket.
//
// Fail-open (D5, AC1.1-3..5, -8): it prints nothing, writes no file and always exits 0.
// - stdin: the first byte must come within `firstByteWait`; all input must end within `inputDeadline`.
// - Input larger than `maxInput` is drained and dropped.
// - The send (connect plus write) is capped by `sendTimeout`.
import Foundation
import SessionNotchCore

signal(SIGPIPE, SIG_IGN)

let maxInput = 1 << 20                 // 1 MiB (AC1.1-4)
let firstByteWait: TimeInterval = 0.025
let inputDeadline: TimeInterval = 0.4
let sendTimeout: TimeInterval = 0.04

let start = ProcessInfo.processInfo.systemUptime
func elapsed() -> TimeInterval { ProcessInfo.processInfo.systemUptime - start }

var input = [UInt8]()
var tooLarge = false
var chunk = [UInt8](repeating: 0, count: 65536)
_ = fcntl(0, F_SETFL, fcntl(0, F_GETFL) | O_NONBLOCK)
readLoop: while true {
    let limit = (input.isEmpty && !tooLarge) ? firstByteWait : inputDeadline
    let left = limit - elapsed()
    if left <= 0 { break }
    var pfd = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
    let pr = poll(&pfd, 1, Int32(max(1, left * 1000)))
    if pr < 0 { if errno == EINTR { continue }; break }
    if pr == 0 { break }
    while true {
        let n = read(0, &chunk, chunk.count)
        if n > 0 {
            if !tooLarge {
                input.append(contentsOf: chunk[0..<n])
                if input.count > maxInput { tooLarge = true; input = [] }
            }
            continue
        }
        if n == 0 { break readLoop }                       // EOF
        if errno == EAGAIN || errno == EINTR { break }      // no more data now: poll again
        break readLoop
    }
}

if !tooLarge, !input.isEmpty {
    let env = ProcessInfo.processInfo.environment
    if let event = HookEvent.fromHookPayload(Data(input), environment: env),
       let line = try? event.encodedLine() {
        EventClient.send(line, to: SocketPaths.socketPath(environment: env), timeout: sendTimeout)
    }
}
exit(0)
