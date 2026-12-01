import Darwin
import Foundation
import Testing
@testable import IslandCore

// The private socket the hook helper reaches Island through: who may connect, what is read, and where an answer goes.
// Real sockets, each test in its own short folder under /tmp (a socket's whole path must fit in 104 bytes), removed after.
// Every wait has a deadline, so a broken server fails its test and never hangs the suite.

// MARK: Helpers

private let allow = AgentWireReply(decision: "allow")
private let newline = UInt8(ascii: "\n")

private func message(_ event: String, payload: String = #"{"session_id":"s1"}"#) -> AgentWireMessage {
    AgentWireMessage(hookEvent: event, payload: Data(payload.utf8), terminalBundleID: "com.apple.Terminal", blocking: true,
                     timeoutSeconds: 600, attended: true)
}

/// A folder under /tmp that does not exist yet (the server makes it), and the socket's path inside it.
private func makePlace() -> (folder: String, socket: URL) {
    let folder = "/tmp/isl-" + UUID().uuidString.prefix(8).lowercased()
    return (folder, URL(fileURLWithPath: folder + "/s"))
}

private func fileStatus(_ path: String) -> stat? {
    var info = stat()
    return lstat(path, &info) == 0 ? info : nil
}

private func fileType(_ path: String) -> mode_t? { fileStatus(path).map { $0.st_mode & S_IFMT } }

/// Polls until `condition` holds or `seconds` pass; never waits longer.
private func eventually(within seconds: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        usleep(2_000)
    }
    return condition()
}

/// Runs `work` on a thread of its own and waits at most `seconds` for it, so a server stuck on its own queue fails the test
/// instead of hanging the suite. A plain thread, not a global dispatch queue: with every test blocking a thread of the
/// concurrency pool, work sent to a global queue may not start for many seconds.
private func finishes(within seconds: TimeInterval = 5, _ work: @escaping @Sendable () -> Void) -> Bool {
    let done = DispatchSemaphore(value: 0)
    Thread {
        work()
        done.signal()
    }.start()
    return done.wait(timeout: .now() + seconds) == .success
}

private func withSocketAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    precondition(bytes.count < MemoryLayout.size(ofValue: address.sun_path), "test socket path too long")
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

private func makePrivateFolder(_ path: String, mode: mode_t = 0o700) throws {
    try #require(mkdir(path, 0o700) == 0, "mkdir \(path): errno \(errno)")
    try #require(chmod(path, mode) == 0)
}

/// A socket file with nobody behind it, as an Island that crashed leaves one: bound, listened on, then closed, never removed.
private func leaveStaleSocket(at path: String) throws {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(fd >= 0)
    defer { close(fd) }
    try #require(withSocketAddress(path) { bind(fd, $0, $1) } == 0, "bind: errno \(errno)")
    try #require(listen(fd, 1) == 0)
}

/// How many bytes wait unread on `fd`, looked at without taking any.
private func unreadBytes(_ fd: Int32) -> Int {
    var buffer = [UInt8](repeating: 0, count: 65_536)
    return max(0, recv(fd, &buffer, buffer.count, MSG_PEEK | MSG_DONTWAIT))
}

/// What the server reported through its callbacks (which run on its queue).
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var receivedMessages: [(id: AgentConnectionID, message: AgentWireMessage)] = []
    private var closedIDs: [AgentConnectionID] = []

    var messages: [(id: AgentConnectionID, message: AgentWireMessage)] { lock.withLock { receivedMessages } }
    var closes: [AgentConnectionID] { lock.withLock { closedIDs } }

    func attach(to server: AgentSocketServer) {
        server.onMessage = { [self] id, message in lock.withLock { receivedMessages.append((id, message)) } }
        server.onClose = { [self] id in lock.withLock { closedIDs.append(id) } }
    }

    func id(of event: String) -> AgentConnectionID? { messages.first { $0.message.hookEvent == event }?.id }
    func closeCount(_ id: AgentConnectionID) -> Int { closes.filter { $0 == id }.count }
}

/// Numbers noted from any thread.
private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var noted: [Int] = []
    var values: [Int] { lock.withLock { noted } }
    func add(_ value: Int) { lock.withLock { noted.append(value) } }
}

/// Bytes handed over from another thread.
private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = Data()
    var data: Data {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// A plain POSIX client, as the helper will be. Non-blocking after it connects; every wait has a deadline.
private final class Client {
    private(set) var fd: Int32

    init?(path: String) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        // A server hanging up mid-write must fail the write, not kill the test run with SIGPIPE.
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard withSocketAddress(path, { connect(fd, $0, $1) }) == 0 else {
            close(fd)
            return nil
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        self.fd = fd
    }

    deinit { hangUp() }

    func hangUp() {
        if fd >= 0 { close(fd) }
        fd = -1
    }

    /// Writes `data`, stopping early when the server hangs up or `seconds` pass. Returns how many bytes went out.
    @discardableResult
    func send(_ data: Data, within seconds: TimeInterval = 5) -> Int {
        let deadline = Date().addingTimeInterval(seconds)
        return data.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            var offset = 0
            while offset < raw.count, Date() < deadline {
                let count = write(fd, base + offset, raw.count - offset)
                if count > 0 {
                    offset += count
                } else if count < 0, errno == EAGAIN || errno == EINTR {
                    var wanted = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&wanted, 1, 50)
                } else {
                    break                                    // EPIPE, ECONNRESET: the server hung up
                }
            }
            return offset
        }
    }

    func send(_ message: AgentWireMessage) { send(AgentWire.encode(message)) }

    /// Whatever has arrived by now, without waiting, and whether the server has hung up.
    func pending() -> (data: Data, ended: Bool) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 { data.append(contentsOf: buffer[0..<count]); continue }
            if count == 0 { return (data, true) }
            if errno == EINTR { continue }
            return (data, errno != EAGAIN)                   // ECONNRESET counts as hung up too
        }
    }

    /// Everything until the server hangs up; `ended` is false when it was still open after `seconds`.
    func readToEnd(within seconds: TimeInterval = 5) -> (data: Data, ended: Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        var data = Data()
        while true {
            let now = pending()
            data.append(now.data)
            if now.ended { return (data, true) }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return (data, false) }
            var wanted = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            _ = poll(&wanted, 1, Int32(min(remaining, 0.1) * 1000) + 1)
        }
    }
}

/// One server in its own folder with a recorder on its callbacks. `finish()` stops it (without risking a hang) and removes
/// the folder.
private final class Harness {
    let folder: String
    let socket: URL
    let server: AgentSocketServer
    let recorder = Recorder()

    init(peerUID: @escaping (Int32) -> uid_t? = AgentSocketServer.systemPeerUID) {
        (folder, socket) = makePlace()
        server = AgentSocketServer(socketURL: socket, peerUID: peerUID)
        recorder.attach(to: server)
    }

    func connect() throws -> Client { try #require(Client(path: socket.path), "could not connect to \(socket.path)") }

    /// Sends a message on a new connection and waits until the server has handed it on.
    func ask(_ event: String) throws -> (client: Client, id: AgentConnectionID) {
        let client = try connect()
        client.send(message(event))
        #expect(eventually { recorder.id(of: event) != nil }, "the message \(event) never arrived")
        return (client, try #require(recorder.id(of: event)))
    }

    /// Lets every callback the server has already scheduled run, without risking a hang.
    func settle() {
        let server = self.server
        #expect(finishes { server.waitForScheduledCallbacks() }, "the server's queue is stuck")
    }

    func finish() {
        let server = self.server
        #expect(finishes { server.stop() }, "stop() did not return")
        try? FileManager.default.removeItem(atPath: folder)
    }
}

// MARK: Who may connect, and the files

@Test(.timeLimit(.minutes(1))) func theFolderIs0700AndTheSocketIs0600() throws {
    let harness = Harness()
    defer { harness.finish() }
    #expect(fileStatus(harness.folder) == nil, "the folder is the server's to make")
    try harness.server.start()

    let folder = try #require(fileStatus(harness.folder))
    #expect(folder.st_mode & S_IFMT == S_IFDIR)
    #expect(folder.st_mode & 0o7777 == 0o700, "got \(String(folder.st_mode & 0o7777, radix: 8))")
    #expect(folder.st_uid == geteuid())
    let socket = try #require(fileStatus(harness.socket.path))
    #expect(socket.st_mode & S_IFMT == S_IFSOCK)
    #expect(socket.st_mode & 0o7777 == 0o600, "got \(String(socket.st_mode & 0o7777, radix: 8))")
    #expect(socket.st_uid == geteuid())
}

@Test(.timeLimit(.minutes(1))) func anExistingPrivateFolderIsUsedAsItIs() throws {
    let harness = Harness()
    defer { harness.finish() }
    try makePrivateFolder(harness.folder)
    try harness.server.start()
    #expect(fileStatus(harness.folder).map { $0.st_mode & 0o7777 } == 0o700)
    _ = try harness.ask("Hello")
}

@Test(.timeLimit(.minutes(1))) func aFolderThatGroupOrOthersCanUseIsRefused() throws {
    for mode: mode_t in [0o750, 0o705, 0o710, 0o701, 0o777] {
        let harness = Harness()
        defer { harness.finish() }
        try makePrivateFolder(harness.folder, mode: mode)
        #expect(throws: AgentSocketServer.StartError.unsafeFolder) { try harness.server.start() }
        #expect(fileStatus(harness.folder).map { $0.st_mode & 0o7777 } == mode, "the folder is refused, not quietly changed")
        #expect(fileStatus(harness.socket.path) == nil, "no socket is made in it")
    }
}

@Test(.timeLimit(.minutes(1))) func aFolderOwnedByAnotherUserIsRefused() throws {
    // A folder of root's that only root may use, as every Mac has; the server only looks at it and makes nothing there.
    try #require(geteuid() != 0, "run as a normal user")
    let rootsFolder = try #require(["/private/var/audit", "/private/var/agentx", "/private/var/backups"].first { path in
        fileStatus(path).map { $0.st_mode & S_IFMT == S_IFDIR && $0.st_uid == 0 && $0.st_mode & 0o077 == 0 } ?? false
    }, "no private folder of root's to try")
    let server = AgentSocketServer(socketURL: URL(fileURLWithPath: rootsFolder + "/isl-s"))
    #expect(throws: AgentSocketServer.StartError.unsafeFolder) { try server.start() }
    #expect(finishes { server.stop() })
}

@Test(.timeLimit(.minutes(1))) func aLinkInPlaceOfTheFolderIsRefused() throws {
    let target = makePlace()
    try makePrivateFolder(target.folder)
    defer { try? FileManager.default.removeItem(atPath: target.folder) }
    let harness = Harness()
    defer { harness.finish() }
    try #require(symlink(target.folder, harness.folder) == 0)
    #expect(throws: AgentSocketServer.StartError.unsafeFolder) { try harness.server.start() }
    #expect(fileStatus(target.folder + "/s") == nil, "nothing is made through the link")
}

@Test(.timeLimit(.minutes(1))) func aPathTooLongForASocketThrowsInsteadOfBeingShortened() throws {
    // sun_path holds 104 bytes with its closing NUL, so 103 bytes of path is the most that fits.
    let folder = makePlace().folder
    defer { try? FileManager.default.removeItem(atPath: folder) }
    let tooLong = URL(fileURLWithPath: folder + "/" + String(repeating: "g", count: 104 - folder.utf8.count - 1))
    let fits = URL(fileURLWithPath: folder + "/" + String(repeating: "f", count: 103 - folder.utf8.count - 1))
    #expect(tooLong.path.utf8.count == 104 && fits.path.utf8.count == 103)

    let refused = AgentSocketServer(socketURL: tooLong)
    #expect(throws: AgentSocketServer.StartError.pathTooLong) { try refused.start() }
    #expect(fileStatus(folder) == nil, "nothing is made for a path that cannot work")

    let server = AgentSocketServer(socketURL: fits)
    let recorder = Recorder()
    recorder.attach(to: server)
    try server.start()
    defer { #expect(finishes { server.stop() }) }
    #expect(fileType(fits.path) == S_IFSOCK)
    let client = try #require(Client(path: fits.path))
    client.send(message("Fits"))
    #expect(eventually { recorder.id(of: "Fits") != nil }, "a path of exactly 103 bytes works")
}

@Test(.timeLimit(.minutes(1))) func aConnectionFromAnotherUserIdIsRefusedBeforeAnythingIsRead() throws {
    let line = AgentWire.encode(message("Intruder"))
    let written = DispatchSemaphore(value: 0)
    let checks = Tally()
    let harness = Harness { fd in
        // Wait (at most 5 s) until the stranger's whole line has been written, then look at it without taking any.
        _ = written.wait(timeout: .now() + 5)
        checks.add(unreadBytes(fd))
        return getuid() + 1
    }
    defer { harness.finish() }
    try harness.server.start()

    let stranger = try harness.connect()
    #expect(stranger.send(line) == line.count)
    written.signal()
    let got = stranger.readToEnd()
    #expect(got.ended, "the server hangs up on another user's connection")
    #expect(got.data.isEmpty, "and writes nothing to it")
    #expect(checks.values == [line.count], "the user id was checked once, while the whole line still sat unread")
    harness.settle()
    #expect(harness.recorder.messages.isEmpty, "onMessage never fires")
    #expect(harness.recorder.closes.isEmpty, "a refused connection never became a connection, so onClose does not fire either")
}

@Test(.timeLimit(.minutes(1))) func aPeerWhoseUserIdCannotBeReadIsRefused() throws {
    let harness = Harness { _ in nil }
    defer { harness.finish() }
    try harness.server.start()
    let client = try harness.connect()
    client.send(message("Unknown"))
    let got = client.readToEnd()
    #expect(got.ended && got.data.isEmpty)
    harness.settle()
    #expect(harness.recorder.messages.isEmpty && harness.recorder.closes.isEmpty)
}

@Test(.timeLimit(.minutes(1))) func theUserIdIsCheckedOnEveryConnection() throws {
    // Own user, stranger, own user: only the stranger is turned away, and the check ran for all three.
    let answers = Tally()
    let harness = Harness { _ in
        answers.add(0)
        return answers.values.count == 2 ? getuid() + 1 : getuid()
    }
    defer { harness.finish() }
    try harness.server.start()

    let first = try harness.ask("First")
    let stranger = try harness.connect()
    stranger.send(message("Stranger"))
    #expect(stranger.readToEnd().ended, "the second connection is refused")
    let third = try harness.ask("Third")
    #expect(answers.values.count == 3)
    #expect(harness.recorder.id(of: "Stranger") == nil)
    #expect(first.id != third.id)
}

@Test func theSystemPeerUserIdIsTheConnectingUser() throws {
    var pair: [Int32] = [-1, -1]
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    defer { close(pair[0]); close(pair[1]) }
    #expect(AgentSocketServer.systemPeerUID(pair[0]) == getuid())

    var pipeEnds: [Int32] = [-1, -1]
    try #require(pipe(&pipeEnds) == 0)
    defer { close(pipeEnds[0]); close(pipeEnds[1]) }
    #expect(AgentSocketServer.systemPeerUID(pipeEnds[0]) == nil, "not a socket: no user id, so the connection would be refused")
}

// MARK: Messages and answers

@Test(.timeLimit(.minutes(1))) func aMessageArrivesWithAConnectionIdAndAReplyGoesOnlyToThatConnection() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    // Three connections, answered middle, last, first: an answer sent to the oldest, the newest or a neighbour shows up.
    let clients = try (0..<3).map { _ in try harness.connect() }
    let events = ["First", "Second", "Third"]
    let firstMessage = message("First", payload: #"{"tool_input":{"command":"ls\nwc -l"}}"#)
    clients[0].send(firstMessage)
    clients[1].send(message("Second"))
    clients[2].send(message("Third"))
    #expect(eventually { harness.recorder.messages.count == 3 }, "every message arrives")
    let ids = try events.map { try #require(harness.recorder.id(of: $0)) }
    #expect(Set(ids).count == 3, "each connection has its own id")
    #expect(harness.recorder.messages.first { $0.id == ids[0] }?.message == firstMessage, "the message arrives whole")

    let replies = [
        AgentWireReply(decision: "allow"),
        AgentWireReply(decision: "deny", message: "Not that one"),
        AgentWireReply(decision: "answer", answer: "Blue"),
    ]
    var open: Set<Int> = [0, 1, 2]
    for index in [1, 2, 0] {
        #expect(harness.server.reply(replies[index], to: ids[index]))
        let got = clients[index].readToEnd()
        #expect(got.data == AgentWire.encode(replies[index]), "\(events[index]) got exactly its own reply line")
        #expect(got.ended, "and then the server hung up on it")
        open.remove(index)
        for other in open {
            let now = clients[other].pending()
            #expect(now.data.isEmpty && !now.ended, "\(events[other]) got nothing and is still open")
        }
    }
}

@Test(.timeLimit(.minutes(1))) func aReplyToAClosedConnectionReturnsFalseAndOnCloseFiredOnce() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    let gone = try harness.ask("Gone")
    let bystander = try harness.ask("Bystander")

    gone.client.hangUp()
    #expect(eventually { harness.recorder.closes.contains(gone.id) }, "the server notices the hang-up")
    #expect(!harness.server.reply(allow, to: gone.id))
    let bystanderNow = bystander.client.pending()
    #expect(bystanderNow.data.isEmpty && !bystanderNow.ended, "a reply to a closed connection writes nothing to any other")

    harness.finish()
    harness.settle()
    #expect(harness.recorder.closeCount(gone.id) == 1, "onClose fired once, and stop() did not fire it again")
    #expect(harness.recorder.closeCount(bystander.id) == 1)
}

@Test(.timeLimit(.minutes(1))) func aReplyToAConnectionThatWasAlreadyAnsweredReturnsFalse() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    let answered = try harness.ask("Answered")
    let other = try harness.ask("Other")

    #expect(harness.server.reply(allow, to: answered.id))
    #expect(!harness.server.reply(AgentWireReply(decision: "deny"), to: answered.id), "an answer goes out at most once")
    let got = answered.client.readToEnd()
    #expect(got.data == AgentWire.encode(allow) && got.ended, "only the first answer was written")
    let otherNow = other.client.pending()
    #expect(otherNow.data.isEmpty && !otherNow.ended, "the refused second answer went nowhere else either")
}

@Test(.timeLimit(.minutes(1))) func aReplyToAnUnknownConnectionOrOneThatHasNotAskedReturnsFalse() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    // The silent connection is accepted before the asking one, so its id is the one just below.
    let silent = try harness.connect()
    let asking = try harness.ask("Asking")
    #expect(asking.id >= 2)

    #expect(!harness.server.reply(allow, to: asking.id - 1), "a connection that asked nothing gets no answer")
    #expect(!harness.server.reply(allow, to: 999), "nor does one that never existed")
    #expect(!harness.server.reply(allow, to: 0))
    let silentNow = silent.pending()
    #expect(silentNow.data.isEmpty && !silentNow.ended)
    let askingNow = asking.client.pending()
    #expect(askingNow.data.isEmpty && !askingNow.ended, "nothing went to the connection that did ask")
    #expect(harness.server.reply(allow, to: asking.id))
    #expect(asking.client.readToEnd().data == AgentWire.encode(allow))
}

@Test(.timeLimit(.minutes(1))) func aSecondLineOnTheSameConnectionIsIgnored() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    let client = try harness.connect()
    // Two good lines in one write: only the first counts.
    client.send(AgentWire.encode(message("First")) + AgentWire.encode(message("Second")))
    #expect(eventually { harness.recorder.id(of: "First") != nil })
    let id = try #require(harness.recorder.id(of: "First"))

    // Then garbage, a third good line and half a megabyte more. The sockets hold only a few kilobytes, so all of it going out
    // means the server read past the garbage and kept the connection open.
    var more = Data("not json at all\n\u{0}{\"deep\":[[[[\n".utf8)
    more.append(AgentWire.encode(message("Third")))
    more.append(Data(repeating: UInt8(ascii: "x"), count: 512 * 1024))
    #expect(client.send(more) == more.count, "the server kept reading the connection")

    #expect(harness.server.reply(allow, to: id), "the connection stayed open for its answer")
    let got = client.readToEnd()
    #expect(got.data == AgentWire.encode(allow) && got.ended)
    #expect(eventually { harness.recorder.closes.contains(id) })
    // onClose runs after every callback scheduled before it, so a wrongly parsed later line would already be here.
    #expect(harness.recorder.messages.map(\.message.hookEvent) == ["First"])
}

@Test(.timeLimit(.minutes(1))) func linesSentAfterTheFirstAreNeverHandedOnEvenWhenThePeerHangsUp() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    let client = try harness.connect()
    client.send(AgentWire.encode(message("First")) + AgentWire.encode(message("Second")))
    #expect(eventually { harness.recorder.id(of: "First") != nil })
    client.send(message("Third"))
    client.hangUp()
    let id = try #require(harness.recorder.id(of: "First"))
    #expect(eventually { harness.recorder.closes.contains(id) })
    #expect(harness.recorder.messages.map(\.message.hookEvent) == ["First"])
}

@Test(.timeLimit(.minutes(1))) func garbageAndAnOversizedLineAreDroppedAndTheConnectionIsClosed() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()

    let garbage = try harness.connect()
    garbage.send(Data("this is not json\n".utf8))
    let garbageGot = garbage.readToEnd()
    #expect(garbageGot.ended && garbageGot.data.isEmpty, "garbage: closed, unanswered")

    let huge = try harness.connect()
    var fiveMegabytes = Data(repeating: UInt8(ascii: "a"), count: 5 * 1_048_576)
    fiveMegabytes.append(newline)
    let written = huge.send(fiveMegabytes)
    #expect(written < fiveMegabytes.count, "the server stopped reading long before the end of a 5 MB line")
    #expect(written < 2 * AgentLimits.maxMessageBytes, "it read about the limit, not much more (wrote \(written))")
    let hugeGot = huge.readToEnd()
    #expect(hugeGot.ended && hugeGot.data.isEmpty, "an oversized line: closed, unanswered")

    #expect(eventually { harness.recorder.closes.count == 2 }, "both connections were closed")
    #expect(harness.recorder.messages.isEmpty, "neither became a message")

    let next = try harness.ask("Next")
    #expect(harness.server.reply(allow, to: next.id), "the server stays healthy for the next client")
    #expect(next.client.readToEnd().data == AgentWire.encode(allow))
}

@Test(.timeLimit(.minutes(1))) func everyKindOfBadFirstLineClosesTheConnectionWithoutAMessage() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()

    let good = AgentWire.encode(message("Good"))
    var utf16 = try #require(String(data: good.dropLast(), encoding: .utf8)?.data(using: .utf16LittleEndian))
    utf16.append(newline)
    var nul = good.dropLast()
    nul.insert(0, at: nul.startIndex + 1)
    var deep = Data((String(repeating: "[", count: 1_000) + String(repeating: "]", count: 1_000)).utf8)
    deep.append(newline)
    let bad: [(String, Data)] = [
        ("empty line", Data([newline])),
        ("JSON of another shape", Data(#"{"hello":"world"}"#.utf8) + Data([newline])),
        ("a reply, not a message", AgentWire.encode(allow)),
        ("UTF-16", utf16),
        ("a NUL byte", Data(nul) + Data([newline])),
        ("nested 1,000 deep", deep),
    ]
    for (what, line) in bad {
        let client = try harness.connect()
        client.send(line)
        let got = client.readToEnd()
        #expect(got.ended && got.data.isEmpty, "\(what): closed, unanswered")
    }
    #expect(eventually { harness.recorder.closes.count == bad.count })
    harness.settle()
    #expect(harness.recorder.messages.isEmpty)
    #expect(Set(harness.recorder.closes).count == bad.count, "onClose once for each")
}

@Test(.timeLimit(.minutes(1))) func aLineOfExactlyTheLimitIsReadAndOneByteMoreIsNot() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()

    // JSON may end in spaces, so one real message padded to an exact length is still a valid line.
    func padded(_ event: String, to length: Int) -> Data {
        var line = AgentWire.encode(message(event)).dropLast()
        line.append(Data(repeating: UInt8(ascii: " "), count: length - line.count))
        line.append(newline)
        return Data(line)
    }
    let atLimit = padded("AtLimit", to: AgentLimits.maxMessageBytes)
    let overLimit = padded("OverLimit", to: AgentLimits.maxMessageBytes + 1)
    try #require(AgentWire.decode(AgentWireMessage.self, from: atLimit)?.hookEvent == "AtLimit", "the padded line is valid")

    let over = try harness.connect()
    over.send(overLimit)
    #expect(over.readToEnd().ended, "one byte over the limit: closed")

    let exact = try harness.connect()
    #expect(exact.send(atLimit) == atLimit.count)
    #expect(eventually { harness.recorder.id(of: "AtLimit") != nil }, "a line of exactly the limit is read")
    #expect(harness.recorder.id(of: "OverLimit") == nil)
}

@Test(.timeLimit(.minutes(1))) func aPeerThatHangsUpBeforeFinishingItsLineDeliversNothing() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    let client = try harness.connect()
    client.send(AgentWire.encode(message("Unfinished")).dropLast())        // no newline
    client.hangUp()
    #expect(eventually { harness.recorder.closes.count == 1 })
    harness.settle()
    #expect(harness.recorder.messages.isEmpty, "half a line is never guessed at")
}

@Test(.timeLimit(.minutes(1))) func aMessageWhoseSenderLeftBeforeItWasAcceptedStillArrives() throws {
    // A reporting event's helper writes its line and exits without waiting. Hold the server inside the first connection's
    // user-id check while a second client connects, writes and hangs up, so the server accepts it only after it has gone.
    let gate = DispatchSemaphore(value: 0)
    let checks = Tally()
    let harness = Harness { _ in
        checks.add(0)
        if checks.values.count == 1 { _ = gate.wait(timeout: .now() + 5) }
        return getuid()
    }
    defer { harness.finish() }
    try harness.server.start()

    let holder = try harness.connect()
    #expect(eventually { checks.values.count == 1 }, "the server is held in the first check")
    let reporter = try harness.connect()
    reporter.send(message("Stop"))
    reporter.hangUp()
    gate.signal()

    #expect(eventually { harness.recorder.id(of: "Stop") != nil }, "the line still arrives")
    let id = try #require(harness.recorder.id(of: "Stop"))
    #expect(eventually { harness.recorder.closes.contains(id) }, "and its connection closes once read")
    #expect(!harness.server.reply(allow, to: id), "nobody is left to answer")
    holder.hangUp()
}

@Test(.timeLimit(.minutes(1))) func aLongReplyArrivesWhole() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    let asking = try harness.ask("Long")
    // Far more than the socket holds at once, so the server must keep writing as the client reads.
    let long = AgentWireReply(decision: "deny", message: String(repeating: "why not? ", count: 30_000))
    let received = DataBox()
    let done = DispatchSemaphore(value: 0)
    let client = asking.client
    Thread {
        received.data = client.readToEnd(within: 10).data
        done.signal()
    }.start()
    #expect(harness.server.reply(long, to: asking.id), "the whole line was written")
    #expect(done.wait(timeout: .now() + 10) == .success)
    #expect(received.data == AgentWire.encode(long))
}

@Test(.timeLimit(.minutes(1))) func aCallbackMayReplyAtOnceWithoutDeadlock() throws {
    let (folder, socket) = makePlace()
    defer { try? FileManager.default.removeItem(atPath: folder) }
    let server = AgentSocketServer(socketURL: socket)
    let results = Tally()
    server.onMessage = { [weak server] id, _ in
        results.add(server?.reply(allow, to: id) == true ? 1 : 0)
    }
    try server.start()
    defer { #expect(finishes { server.stop() }, "stop() did not return") }
    let client = try #require(Client(path: socket.path))
    client.send(message("Quick"))
    #expect(client.readToEnd().data == AgentWire.encode(allow), "the answer given inside onMessage arrives")
    #expect(eventually { results.values == [1] })
}

@Test(.timeLimit(.minutes(1))) func manyConnectionsAnsweredFromManyThreadsEachGetOnlyTheirOwnAnswer() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    let count = 24
    let clients = try (0..<count).map { _ in try harness.connect() }
    for (index, client) in clients.enumerated() { client.send(message("Client\(index)")) }
    #expect(eventually { harness.recorder.messages.count == count })
    let ids = try (0..<count).map { try #require(harness.recorder.id(of: "Client\($0)")) }
    #expect(Set(ids).count == count)

    // Every answer from a thread of its own, all let go at once.
    let server = harness.server
    let replied = Tally()
    let go = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    for index in 0..<count {
        let id = ids[index]
        Thread {
            _ = go.wait(timeout: .now() + 5)
            replied.add(server.reply(AgentWireReply(decision: "answer", answer: "for \(index)"), to: id) ? 1 : 0)
            done.signal()
        }.start()
    }
    for _ in 0..<count { go.signal() }
    for _ in 0..<count { #expect(done.wait(timeout: .now() + 10) == .success, "a reply did not return") }
    #expect(replied.values.count == count && replied.values.allSatisfy { $0 == 1 })
    for (index, client) in clients.enumerated() {
        let got = client.readToEnd()
        #expect(got.data == AgentWire.encode(AgentWireReply(decision: "answer", answer: "for \(index)")), "client \(index)")
    }
}

// MARK: Stale and live sockets

@Test(.timeLimit(.minutes(1))) func aStaleSocketFileIsReplacedAndALiveOneIsNeverStolen() throws {
    let first = Harness()
    defer { first.finish() }
    try makePrivateFolder(first.folder)
    try leaveStaleSocket(at: first.socket.path)
    #expect(fileType(first.socket.path) == S_IFSOCK, "a leftover socket file with nobody behind it")

    try first.server.start()
    let early = try first.ask("Early")
    let liveFile = try #require(fileStatus(first.socket.path))

    // A second Island on the same folder: the socket is live, so it must not take it.
    let second = AgentSocketServer(socketURL: first.socket)
    let secondRecorder = Recorder()
    secondRecorder.attach(to: second)
    #expect(throws: AgentSocketServer.StartError.addressInUse) { try second.start() }
    #expect(fileStatus(first.socket.path)?.st_ino == liveFile.st_ino, "the live socket file is untouched")
    #expect(finishes { second.stop() })
    #expect(fileStatus(first.socket.path)?.st_ino == liveFile.st_ino, "stopping the server that never started leaves it too")

    // The first keeps working: its open connection and a new one.
    #expect(first.server.reply(allow, to: early.id))
    #expect(early.client.readToEnd().data == AgentWire.encode(allow))
    let later = try first.ask("Later")
    #expect(first.server.reply(allow, to: later.id))
    #expect(later.client.readToEnd().data == AgentWire.encode(allow))
    #expect(secondRecorder.messages.isEmpty)
}

@Test(.timeLimit(.minutes(1))) func aFileThatIsNotASocketIsNeverUnlinked() throws {
    let harness = Harness()
    defer { harness.finish() }
    try makePrivateFolder(harness.folder)
    let path = harness.socket.path
    try Data("keep me".utf8).write(to: harness.socket)

    #expect(throws: AgentSocketServer.StartError.notASocket) { try harness.server.start() }
    #expect(finishes { harness.server.stop() })
    #expect(FileManager.default.contents(atPath: path) == Data("keep me".utf8), "a plain file at the path is left alone")

    try FileManager.default.removeItem(atPath: path)
    try #require(mkdir(path, 0o700) == 0)
    #expect(throws: AgentSocketServer.StartError.notASocket) { try harness.server.start() }
    #expect(fileType(path) == S_IFDIR, "so is a folder")

    try FileManager.default.removeItem(atPath: path)
    let elsewhere = makePlace()
    try makePrivateFolder(elsewhere.folder)
    defer { try? FileManager.default.removeItem(atPath: elsewhere.folder) }
    try leaveStaleSocket(at: elsewhere.socket.path)
    try #require(symlink(elsewhere.socket.path, path) == 0)
    #expect(throws: AgentSocketServer.StartError.notASocket) { try harness.server.start() }
    #expect(fileType(path) == S_IFLNK, "and a link, even to a stale socket")
    #expect(fileType(elsewhere.socket.path) == S_IFSOCK)
}

// MARK: Stopping, ids, and every way a connection ends

@Test(.timeLimit(.minutes(1))) func stopClosesEveryConnectionAndRemovesTheSocketFile() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    let silent = try harness.connect()
    let first = try harness.ask("First")                    // accepted after the silent one, so that one is in too
    let second = try harness.ask("Second")

    #expect(finishes { harness.server.stop() })
    #expect(fileStatus(harness.socket.path) == nil, "the socket file is gone")
    for client in [silent, first.client, second.client] {
        let got = client.readToEnd()
        #expect(got.ended && got.data.isEmpty, "every connection is closed, unanswered")
    }
    #expect(eventually { harness.recorder.closes.count == 3 })
    harness.settle()
    #expect(Set(harness.recorder.closes).count == 3, "onClose once for each, the silent one included")
    #expect(harness.recorder.closes.contains(first.id) && harness.recorder.closes.contains(second.id))
    #expect(!harness.server.reply(allow, to: first.id), "nothing is left to answer")
    #expect(Client(path: harness.socket.path) == nil, "nobody can connect any more")
}

@Test(.timeLimit(.minutes(1))) func stopTwiceStopBeforeStartAndStartTwiceAreHarmless() throws {
    let harness = Harness()
    defer { harness.finish() }
    #expect(finishes { harness.server.stop() }, "stop before start")
    try harness.server.start()
    try harness.server.start()                              // already listening: nothing changes
    let asking = try harness.ask("One")
    #expect(finishes { harness.server.stop() })
    #expect(finishes { harness.server.stop() }, "stop twice")
    harness.settle()
    #expect(harness.recorder.closes == [asking.id], "the second stop closes nothing again")

    try harness.server.start()
    let again = try harness.ask("Two")
    #expect(harness.server.reply(allow, to: again.id), "start after stop works")
    #expect(again.client.readToEnd().data == AgentWire.encode(allow))
}

@Test(.timeLimit(.minutes(1))) func connectionIdsStartAtOneAndAreNeverReusedAcrossStopAndStart() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    let one = try harness.ask("One")
    let two = try harness.ask("Two")
    #expect(one.id == 1 && two.id == 2)
    #expect(finishes { harness.server.stop() })

    try harness.server.start()
    let three = try harness.ask("Three")
    #expect(three.id == 3, "the count goes on after a restart, so an old id never names a new connection")
}

@Test(.timeLimit(.minutes(1))) func onCloseFiresExactlyOnceHoweverTheConnectionEnds() throws {
    let harness = Harness()
    defer { harness.finish() }
    try harness.server.start()
    let closes = { harness.recorder.closes.count }

    let hangsUpAfterAsking = try harness.ask("HangsUp")                       // 1: the peer hangs up after its message
    hangsUpAfterAsking.client.hangUp()
    #expect(eventually { closes() == 1 })

    let silent = try harness.connect()                                       // 2: the peer hangs up having said nothing
    silent.hangUp()
    #expect(eventually { closes() == 2 })

    let answered = try harness.ask("Answered")                               // 3: the server answers
    #expect(harness.server.reply(allow, to: answered.id))
    #expect(eventually { closes() == 3 })
    answered.client.hangUp()

    let garbled = try harness.connect()                                      // 4: a bad first line
    garbled.send(Data("garbage\n".utf8))
    #expect(eventually { closes() == 4 })

    let oversized = try harness.connect()                                    // 5: too long a line
    oversized.send(Data(repeating: UInt8(ascii: "z"), count: AgentLimits.maxMessageBytes + 100_000))
    #expect(eventually { closes() == 5 })

    let stopped = try harness.ask("Stopped")                                 // 6: stop()
    #expect(finishes { harness.server.stop() })
    #expect(eventually { closes() == 6 })
    harness.settle()

    #expect(harness.recorder.closes.sorted() == Array(1...6), "each of the six connections closed exactly once")
    #expect(harness.recorder.closes.contains(stopped.id))
}
