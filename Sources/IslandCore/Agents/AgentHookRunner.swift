import Darwin
import Foundation

/// The helper's end of one connection to Island: it sends one line and, for a blocking event, reads one line back.
public protocol AgentClientConnection {
    /// Writes the whole line; false when it could not (the other end is gone, or took too long).
    func send(_ line: Data) -> Bool
    /// The next line from the other end, with its newline, waiting at most `timeout` seconds. nil when the other end closed or
    /// the time ran out, and also for a line cut off before its newline or longer than `AgentLimits.maxMessageBytes`.
    func readLine(timeout: TimeInterval) -> Data?
}

/// What `island-hook`, the command Claude Code's hooks run, does, as a function so it can be tested. It reads the hook's JSON
/// from stdin, sends it to Island over the private socket, and for a blocking event (the permission request) waits for Island's
/// answer on that same connection and gives back the decision JSON Claude Code reads from stdout.
///
/// It fails open: whatever goes wrong (Island not running, a refused or silent socket, a garbled message or answer, a payload
/// too big for the wire, bad arguments) the result is no output and exit code 0, which makes Claude Code show its own prompt.
/// It never exits 2, which would block the tool, and it writes nothing to stderr. It has no effect on the process it runs in.
///
/// It never half-closes its connection: Island reads the end of a connection as "the helper is gone" and closes it, so the helper
/// keeps it open until it has its answer, gives up, or exits.
public enum AgentHookRunner {
    /// A connection that cannot be made in this long is not made.
    static let connectTimeoutSeconds: TimeInterval = 2
    /// Writing the line gets this long; Island reads at once, so a stuck write means Island is stuck.
    static let writeTimeoutSeconds: TimeInterval = 2
    /// A blocking event stops waiting this long before its hook timeout, so Claude Code never has to kill the helper.
    /// With less than that (or exactly that) to spare, it waits one second.
    static let minimumWaitSeconds: TimeInterval = 1

    private static let noOutput: (stdout: Data?, exitCode: Int32) = (nil, 0)

    /// Runs the helper once. `arguments` are the command line after the program's name:
    /// `--socket <path> --event <name> [--blocking] [--timeout <seconds>] --managed-by-island` (the last is only a mark that
    /// Island put the hook there; the order does not matter). `stdin` is the hook's payload. `margin` is how many seconds
    /// before `--timeout` a blocking event stops waiting. `connect` makes the connection to the socket at the given path;
    /// the default checks that the server there is the helper's own user's.
    public static func run(arguments: [String], stdin: Data, parentPID: Int32 = getppid(), margin: TimeInterval = 5,
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           connect: (String) -> AgentClientConnection? = AgentHookRunner.connectToSocket) -> (stdout: Data?, exitCode: Int32) {
        guard let options = Options(arguments) else { return noOutput }

        // Everything is made, and checked, before anything is sent: a line that cannot fit on the wire is never started.
        // (The payload is base64 inside the line, so the line check below is the real one; this only saves encoding a huge payload.)
        guard stdin.count <= AgentLimits.maxMessageBytes else { return noOutput }
        let message = AgentWireMessage(
            hookEvent: options.event,
            payload: stdin,
            terminalBundleID: ProcessAncestry.terminalBundleID(startingAt: parentPID),
            blocking: options.blocking,
            timeoutSeconds: options.timeoutSeconds,
            attended: isAttended(environment)
        )
        let line = AgentWire.encode(message)
        // The line ends in a newline that does not count toward the limit. A bare newline is what a failed encoding gives.
        guard line.count > 1, line.count - 1 <= AgentLimits.maxMessageBytes else { return noOutput }

        guard let connection = connect(options.socket), connection.send(line) else { return noOutput }
        // A reporting event does not wait for anything: the connection closes as the helper leaves, and Island reads the line.
        guard options.blocking else { return noOutput }

        let timeout = TimeInterval(options.timeoutSeconds)
        let wait = timeout > margin ? timeout - margin : minimumWaitSeconds
        guard let replyLine = connection.readLine(timeout: wait),
              let reply = AgentWire.decode(AgentWireReply.self, from: replyLine),
              let decision = decision(for: reply) else { return noOutput }
        // Only the adapter says what Claude Code reads: nil when this decision makes no sense for this request.
        return (ClaudeCodeAdapter.output(for: decision, hookEvent: options.event, payload: stdin), 0)
    }

    /// Whether a person sits at the agent: false for `claude -p` runs, which say so in their environment.
    static func isAttended(_ environment: [String: String]) -> Bool {
        !(environment["CLAUDE_CODE_ENTRYPOINT"] == "sdk-cli" || environment["CLAUDE_CODE_SESSION_ATTENDED"] == "0")
    }

    /// Island's word, as a decision. "none" and anything unknown give nil: no decision is never turned into an answer.
    private static func decision(for reply: AgentWireReply) -> AgentDecision? {
        switch reply.decision {
        case "allow": .allow
        case "deny": .deny(message: reply.message)
        case "answer": .answer(label: reply.answer ?? "")
        default: nil
        }
    }

    // MARK: Arguments

    /// The command line, strictly: a missing or empty value, a value that looks like the next flag, a timeout that is not a
    /// whole number of seconds above zero, an unknown flag, a stray word or a flag given twice is no command line at all.
    struct Options {
        var socket: String
        var event: String
        var blocking: Bool
        var timeoutSeconds: Int

        init?(_ arguments: [String]) {
            var socket: String?
            var event: String?
            var timeout: Int?
            var blocking = false
            var marked = false
            var index = 0
            while index < arguments.count {
                let flag = arguments[index]
                switch flag {
                case "--blocking":
                    guard !blocking else { return nil }
                    blocking = true
                    index += 1
                case "--managed-by-island":
                    guard !marked else { return nil }
                    marked = true
                    index += 1
                case "--socket", "--event", "--timeout":
                    guard index + 1 < arguments.count else { return nil }
                    let value = arguments[index + 1]
                    guard !value.isEmpty, !value.hasPrefix("--") else { return nil }
                    switch flag {
                    case "--socket":
                        guard socket == nil else { return nil }
                        socket = value
                    case "--event":
                        guard event == nil else { return nil }
                        event = value
                    default:
                        guard timeout == nil, let seconds = Int(value), seconds > 0 else { return nil }
                        timeout = seconds
                    }
                    index += 2
                default:
                    return nil
                }
            }
            guard let socket, let event else { return nil }
            self.socket = socket
            self.event = event
            self.blocking = blocking
            self.timeoutSeconds = timeout ?? AgentLimits.hookTimeoutSeconds
        }
    }

    // MARK: Standard input

    /// Reads `fd` (standard input) until it ends or `limit` bytes are in, and no further, so a runaway payload cannot fill the
    /// helper's memory. One byte more than the wire allows is read by default: that is how a payload that is too long is told
    /// from one that is exactly the limit. A read that fails ends the input where it is.
    public static func readInput(from fd: Int32 = STDIN_FILENO, limit: Int = AgentLimits.maxMessageBytes + 1) -> Data {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while data.count < limit {
            let count = read(fd, &chunk, min(chunk.count, limit - data.count))
            if count > 0 {
                data.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN {
                guard waitForDescriptor(fd, events: Int16(POLLIN), until: .distantFuture) else { break }
            } else {
                break
            }
        }
        return data
    }

    // MARK: The socket

    /// Connects to Island's socket, within `connectTimeoutSeconds`, and only to a server of the helper's own user.
    public static func connectToSocket(_ path: String) -> AgentClientConnection? {
        connectToSocket(path, peerUID: AgentSocketServer.systemPeerUID, ownUID: geteuid(), connectTimeout: connectTimeoutSeconds)
    }

    /// Connects to the socket at `path`. nil when it cannot be done in `connectTimeout` seconds (no such socket, nobody
    /// listening, a path that does not fit an address), and when the process listening is not `ownUID`'s: `peerUID` says who
    /// is at the other end of the connected descriptor (nil: it cannot be told). That check is made on the connected socket,
    /// before a single byte is sent, so a stand-in for Island can neither read the hook's payload nor answer "allow".
    public static func connectToSocket(_ path: String, peerUID: (Int32) -> uid_t?, ownUID: uid_t, connectTimeout: TimeInterval) -> AgentClientConnection? {
        let bytes = Array(path.utf8CString)
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        // The path and its closing NUL must fit in `sun_path`; a longer one is refused, never shortened. No NUL inside it either.
        guard bytes.count > 1, bytes.count <= MemoryLayout.size(ofValue: address.sun_path), !bytes.dropLast().contains(0) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            bytes.withUnsafeBytes { target.copyMemory(from: $0) }
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        // No SIGPIPE if Island hangs up while a line is being written: the write fails instead.
        var on: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0,
              establish(fd, to: address, before: Date().addingTimeInterval(connectTimeout)),
              let uid = peerUID(fd), uid == ownUID else {
            close(fd)
            return nil
        }
        return SocketConnection(fd: fd)
    }

    /// Connects the non-blocking `fd`, waiting for it at most until `deadline`.
    private static func establish(_ fd: Int32, to address: sockaddr_un, before deadline: Date) -> Bool {
        var address = address
        while true {
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if result == 0 { return true }
            switch errno {
            case EISCONN:
                return true
            case EINTR:
                continue
            case EINPROGRESS, EALREADY:
                guard waitForDescriptor(fd, events: Int16(POLLOUT), until: deadline) else { return false }
                var failure: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                return getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length) == 0 && failure == 0
            case EAGAIN:
                // The server's queue of waiting connections is full: try again for as long as there is time.
                guard deadline.timeIntervalSinceNow > 0 else { return false }
                usleep(10_000)
            default:
                return false
            }
        }
    }

    /// Waits until `fd` has one of `events` (or has failed or hung up, which the next read or write then reports), at most
    /// until `deadline`. False when the time ran out or the wait itself failed.
    fileprivate static func waitForDescriptor(_ fd: Int32, events: Int16, until deadline: Date) -> Bool {
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return false }
            var item = pollfd(fd: fd, events: events, revents: 0)
            let ready = poll(&item, 1, Int32(min(remaining, 1) * 1000) + 1)
            if ready > 0 { return true }
            if ready < 0, errno != EINTR { return false }
        }
    }
}

/// A connected socket to Island. Non-blocking, with every wait on a deadline. It closes when it is let go.
private final class SocketConnection: AgentClientConnection, @unchecked Sendable {
    private let fd: Int32
    private static let newline = UInt8(ascii: "\n")

    init(fd: Int32) { self.fd = fd }

    deinit { close(fd) }

    func send(_ line: Data) -> Bool {
        let deadline = Date().addingTimeInterval(AgentHookRunner.writeTimeoutSeconds)
        return line.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let count = write(fd, base + offset, raw.count - offset)
                if count > 0 {
                    offset += count
                    continue
                }
                if count < 0, errno == EINTR { continue }
                // EPIPE and the like: Island is gone. Only a full buffer is worth waiting for.
                guard count < 0, errno == EAGAIN,
                      AgentHookRunner.waitForDescriptor(fd, events: Int16(POLLOUT), until: deadline) else { return false }
            }
            return true
        }
    }

    func readLine(timeout: TimeInterval) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        let limit = AgentLimits.maxMessageBytes + 1               // the longest line there is, with its newline
        var line = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                if let end = chunk[0..<count].firstIndex(of: Self.newline) {
                    line.append(contentsOf: chunk[0...end])        // whatever follows the first line is never looked at
                    return line.count <= limit ? line : nil
                }
                line.append(contentsOf: chunk[0..<count])
                if line.count > limit { return nil }
            } else if count == 0 {
                return nil                                         // closed before a whole line came: no decision
            } else if errno == EINTR {
                continue
            } else {
                guard errno == EAGAIN, AgentHookRunner.waitForDescriptor(fd, events: Int16(POLLIN), until: deadline) else { return nil }
            }
        }
    }
}
