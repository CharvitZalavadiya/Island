import Darwin
import Foundation

/// Island's end of the private socket the `island-hook` helper connects to. One connection carries one request (one line of
/// `AgentWire` JSON) and, for a blocking event, gets back one reply line on that same connection, which then closes.
///
/// Who may connect: only a process of the same user. The socket's folder belongs to the user with mode 0700, the socket is
/// 0600, and every accepted connection's user id is checked before a single byte of it is read; any other is closed unread.
/// What is read: the first line, at most `AgentLimits.maxMessageBytes`. A first line that is not a valid message closes the
/// connection unanswered, and whatever comes after the first line is read and dropped, never parsed.
/// Where an answer goes: only to the connection whose request it is, and at most once.
///
/// All state lives on one serial queue. `onMessage` and `onClose` run on it, one at a time and never inside `reply` or `stop`
/// (they are queued behind the work that caused them), so a callback may call either, and both may be called from any thread.
public final class AgentSocketServer: @unchecked Sendable {
    public enum StartError: Error, Equatable, Sendable {
        /// The path does not fit in a socket address (`sun_path`: 104 bytes with its closing NUL). It is never shortened.
        case pathTooLong
        /// The socket's folder is not a plain folder of this user's that only they can use (group or other bits, another
        /// owner, a link). It is refused as it is, not changed.
        case unsafeFolder
        /// Something other than a socket sits at the socket's path. It is left exactly where it is.
        case notASocket
        /// A server is already listening on the socket (another Island on the same data folder). Its socket is left alone.
        case addressInUse
        /// A system call failed, with its errno.
        case system(call: String, code: Int32)
    }

    /// Called once for each connection's first line that is a valid message.
    public var onMessage: (@Sendable (AgentConnectionID, AgentWireMessage) -> Void)? {
        get { handlerLock.withLock { messageHandler } }
        set { handlerLock.withLock { messageHandler = newValue } }
    }

    /// Called exactly once for each accepted connection when it ends, whoever ended it, whether or not it sent a message.
    public var onClose: (@Sendable (AgentConnectionID) -> Void)? {
        get { handlerLock.withLock { closeHandler } }
        set { handlerLock.withLock { closeHandler = newValue } }
    }

    public init(socketURL: URL, ownUID: uid_t = getuid(), peerUID: @escaping (Int32) -> uid_t? = AgentSocketServer.systemPeerUID) {
        socketPath = Self.fileSystemPath(socketURL)
        folderPath = Self.fileSystemPath(socketURL.deletingLastPathComponent())
        self.ownUID = ownUID
        self.peerUID = peerUID
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        // Nobody can be told any more; just let go of the descriptors and the file.
        listener?.cancel()
        for connection in connections.values { connection.source.cancel() }
        removeSocketFile()
    }

    /// The user id of the process at the other end of a connected Unix socket, or nil when the system cannot say.
    public static func systemPeerUID(_ fd: Int32) -> uid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    /// Makes the folder if needed, replaces a stale socket file, and starts listening. Does nothing when already listening.
    public func start() throws {
        try onQueue { try startListening() }
    }

    /// Closes the listener and every connection (each gets its `onClose`) and removes the socket file. Safe to call twice,
    /// or before `start()`; `start()` works again afterwards.
    public func stop() {
        onQueue {
            removeSocketFile()
            listener?.cancel()
            listener = nil
            for id in connections.keys.sorted() { drop(id) }
        }
    }

    /// Writes `reply` as one line to connection `id` and closes it. True only when that connection was open, had sent its
    /// request, and took the whole line; false (and nothing written anywhere) for an unknown, closed or answered one.
    @discardableResult
    public func reply(_ reply: AgentWireReply, to id: AgentConnectionID) -> Bool {
        let line = AgentWire.encode(reply)
        return onQueue {
            guard let connection = connections[id], connection.delivered else { return false }
            let written = Self.writeAll(line, to: connection.fd)
            drop(id)
            return written
        }
    }

    /// Returns once every callback scheduled so far has run. For tests; never call it from a callback.
    func waitForScheduledCallbacks() {
        guard DispatchQueue.getSpecific(key: queueKey) == nil else { return }
        queue.sync {}
    }

    // MARK: Private

    private final class Connection {
        let fd: Int32
        let source: DispatchSourceRead
        /// The first line so far.
        var line = Data()
        /// Set once the first line was handed on: from then on whatever the peer sends is read and dropped.
        var delivered = false

        init(fd: Int32, source: DispatchSourceRead) {
            self.fd = fd
            self.source = source
        }
    }

    /// A peer that stops reading gets this long to take its answer, so a stuck helper can never hold up the queue for good.
    private static let writeTimeout: TimeInterval = 2

    /// Paths as the file system spells them, each ending in its NUL.
    private let socketPath: [CChar]
    private let folderPath: [CChar]
    private let ownUID: uid_t
    private let peerUID: (Int32) -> uid_t?
    private let queue = DispatchQueue(label: "Island.AgentSocketServer")
    private let queueKey = DispatchSpecificKey<Void>()
    private let handlerLock = NSLock()
    private var messageHandler: (@Sendable (AgentConnectionID, AgentWireMessage) -> Void)?
    private var closeHandler: (@Sendable (AgentConnectionID) -> Void)?

    // Only touched on `queue`.
    private var listener: DispatchSourceRead?
    /// The socket file this server made, so `stop` removes that file and never one another server made since.
    private var boundFile: (device: dev_t, inode: ino_t)?
    private var connections: [AgentConnectionID: Connection] = [:]
    /// Ids are never reused, not even across `stop()` and `start()`: an old id can never name a new connection.
    private var nextID: AgentConnectionID = 1
    private var readBuffer = [UInt8](repeating: 0, count: 65_536)

    /// Runs `work` on the queue: right here when already on it (a callback calling `reply`), else waiting for it.
    private func onQueue<T>(_ work: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return try work() }
        return try queue.sync(execute: work)
    }

    private func startListening() throws {
        guard listener == nil else { return }
        guard socketPath.count <= MemoryLayout.size(ofValue: sockaddr_un().sun_path) else { throw StartError.pathTooLong }
        try prepareFolder()
        try clearStaleSocket()

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.system(call: "socket", code: errno) }
        guard Self.configure(fd) else {
            let code = errno
            close(fd)
            throw StartError.system(call: "fcntl", code: code)
        }
        // Made under umask 0077, so the file is never looser than 0700, not even for the moment before the chmod.
        let previousMask = umask(0o077)
        let bound = withSocketAddress { bind(fd, $0, $1) }
        let bindError = errno
        umask(previousMask)
        guard bound == 0 else {
            close(fd)
            throw bindError == EADDRINUSE ? StartError.addressInUse : StartError.system(call: "bind", code: bindError)
        }
        func abandon(_ call: String) -> StartError {
            let code = errno
            close(fd)
            unlink(socketPath)
            return .system(call: call, code: code)
        }
        guard chmod(socketPath, 0o600) == 0 else { throw abandon("chmod") }
        var info = stat()
        guard lstat(socketPath, &info) == 0 else { throw abandon("lstat") }
        guard listen(fd, SOMAXCONN) == 0 else { throw abandon("listen") }
        boundFile = (info.st_dev, info.st_ino)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptWaiting(on: fd) }
        source.setCancelHandler { close(fd) }
        listener = source
        source.resume()
    }

    /// The folder must be a real folder of this user's (the effective user, who owns what the server makes) with no group or
    /// other permission bits. One that is not is refused as it is: quietly tightening it would hide that someone loosened it.
    private func prepareFolder() throws {
        if mkdir(folderPath, 0o700) == 0 {
            // mkdir honours the umask, which only ever takes bits away; make it exactly 0700 in case it took the owner's.
            guard chmod(folderPath, 0o700) == 0 else { throw StartError.system(call: "chmod", code: errno) }
        } else if errno != EEXIST {
            throw StartError.system(call: "mkdir", code: errno)
        }
        var info = stat()
        guard lstat(folderPath, &info) == 0 else { throw StartError.system(call: "lstat", code: errno) }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw StartError.unsafeFolder
        }
    }

    /// A socket file left by an Island that crashed looks exactly like a live one; only trying to connect tells them apart.
    /// Refused: nobody listens, so it is removed. Accepted: another server lives there and is left alone. Not a socket: left.
    private func clearStaleSocket() throws {
        var before = stat()
        guard lstat(socketPath, &before) == 0 else {
            if errno == ENOENT { return }
            throw StartError.system(call: "lstat", code: errno)
        }
        guard before.st_mode & S_IFMT == S_IFSOCK else { throw StartError.notASocket }

        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw StartError.system(call: "socket", code: errno) }
        defer { close(probe) }
        guard Self.configure(probe) else { throw StartError.system(call: "fcntl", code: errno) }
        let connected = withSocketAddress { connect(probe, $0, $1) }
        let code = errno
        if connected == 0 || code == EINPROGRESS || code == EAGAIN { throw StartError.addressInUse }
        guard code == ECONNREFUSED || code == ENOENT else { throw StartError.system(call: "connect", code: code) }

        // Remove only the very file that refused, never one that took its place meanwhile.
        var now = stat()
        guard lstat(socketPath, &now) == 0 else { return }
        guard now.st_dev == before.st_dev, now.st_ino == before.st_ino else { throw StartError.addressInUse }
        guard unlink(socketPath) == 0 || errno == ENOENT else { throw StartError.system(call: "unlink", code: errno) }
    }

    private func removeSocketFile() {
        guard let file = boundFile else { return }
        boundFile = nil
        var info = stat()
        if lstat(socketPath, &info) == 0, info.st_dev == file.device, info.st_ino == file.inode { unlink(socketPath) }
    }

    private func acceptWaiting(on listenerFD: Int32) {
        while true {
            let fd = accept(listenerFD, nil, nil)
            if fd < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return                                       // nothing more waiting (the source fires again when there is)
            }
            // Before anything is read: another user's connection (or one whose user cannot be told) is closed unread. It never
            // became a connection, so it gets no id and no callback.
            guard let uid = peerUID(fd), uid == ownUID, Self.configure(fd) else {
                close(fd)
                continue
            }
            let id = nextID
            nextID += 1
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.readWaiting(on: id) }
            // The descriptor closes only once the source has let go of it, so its number cannot be reused while watched.
            source.setCancelHandler { close(fd) }
            connections[id] = Connection(fd: fd, source: source)
            source.resume()
        }
    }

    private func readWaiting(on id: AgentConnectionID) {
        guard let connection = connections[id] else { return }
        let count = readBuffer.withUnsafeMutableBytes { read(connection.fd, $0.baseAddress, $0.count) }
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        // End of file means the helper is gone: it never half-closes, it keeps the connection open to wait for its answer.
        guard count > 0 else { return drop(id) }
        guard !connection.delivered else { return }          // one message per connection: the rest is dropped unread

        let newline = readBuffer.withUnsafeBytes { bytes -> Int? in
            guard let base = bytes.baseAddress, let found = memchr(base, Int32(UInt8(ascii: "\n")), count) else { return nil }
            return base.distance(to: UnsafeRawPointer(found))
        }
        guard let end = newline else {
            connection.line.append(contentsOf: readBuffer[0..<count])
            if connection.line.count > AgentLimits.maxMessageBytes { drop(id) }   // no newline within the limit: never a line
            return
        }
        connection.line.append(contentsOf: readBuffer[...end])
        let line = connection.line
        connection.line = Data()
        // A garbled, oversized or wrongly shaped first line answers nothing: the connection just closes.
        guard let message = AgentWire.decode(AgentWireMessage.self, from: line) else { return drop(id) }
        connection.delivered = true
        let handler = onMessage
        queue.async { handler?(id, message) }
    }

    /// Ends a connection: forgets it, stops reading (the descriptor closes in the source's cancel handler), and schedules
    /// `onClose`. Exactly once per connection, because only the first call still finds it.
    private func drop(_ id: AgentConnectionID) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        connection.source.cancel()
        let handler = onClose
        queue.async { handler?(id) }
    }

    /// Writes all of `data` to a non-blocking socket, waiting for room at most `writeTimeout` in all.
    private static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        let deadline = Date().addingTimeInterval(writeTimeout)
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let count = write(fd, base + offset, raw.count - offset)
                if count > 0 {
                    offset += count
                    continue
                }
                if count < 0, errno == EINTR { continue }
                guard count < 0, errno == EAGAIN else { return false }   // EPIPE and the like: the peer is gone
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else { return false }
                var room = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                _ = poll(&room, 1, Int32(remaining * 1000) + 1)
            }
            return true
        }
    }

    /// Every descriptor: no SIGPIPE when the peer is gone (the write fails instead), not inherited by programs Island starts
    /// (an inherited listener would keep a dead Island's socket looking alive), and never blocking the queue.
    private static func configure(_ fd: Int32) -> Bool {
        var flag: Int32 = 1
        var length = socklen_t(MemoryLayout<Int32>.size)
        // A connection whose helper already sent its line and left (a reporting event does not wait) refuses setsockopt with
        // EINVAL, but it took the flag over from the listener when it was accepted. What counts is that the flag is on.
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, length)
        flag = 0
        guard getsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, &length) == 0, flag != 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { return false }
        let flags = fcntl(fd, F_GETFL)
        return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
    }

    /// A file URL's path as the file system spells it, ending in its NUL.
    private static func fileSystemPath(_ url: URL) -> [CChar] {
        url.withUnsafeFileSystemRepresentation { path in
            path.map { Array(UnsafeBufferPointer(start: $0, count: strlen($0) + 1)) }
        } ?? [0]
    }

    /// The socket's address. `start` has checked that the path and its NUL fit in `sun_path`.
    private func withSocketAddress<T>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { sunPath in
            socketPath.withUnsafeBytes { sunPath.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(sunPath.count))) }
        }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}
