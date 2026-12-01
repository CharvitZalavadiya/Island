import Darwin
import Foundation
import Testing
@testable import IslandCore

// The `island-hook` helper, as a function: what it sends Island, what it prints for Claude Code, and every way it must stay quiet.
// Most tests run it against a real AgentSocketServer. Nothing here ever waits for good: every wait has a deadline, and the helper
// itself (which blocks) runs on a plain thread, because with every test thread busy a global dispatch queue may not start for seconds.

// MARK: Fixtures

private let permissionPayload = Data(
    #"{"session_id":"s1","cwd":"/tmp/project","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -rf build"}}"#.utf8)

private let questionPayload = Data(
    #"{"session_id":"s1","cwd":"/tmp/project","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which colour?","header":"Colour","multiSelect":false,"options":[{"label":"Red","description":"warm"},{"label":"Blue","description":"cool"}]}],"metadata":{"source":"keep me"}}}"#.utf8)

private let allowJSON = Data(#"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#.utf8)
private let newline = UInt8(ascii: "\n")

/// The helper's arguments, as the hook command line gives them.
private func arguments(_ socket: String, event: String = "PermissionRequest", blocking: Bool = true, timeout: Int? = 600) -> [String] {
    var result = ["--socket", socket, "--event", event]
    if blocking { result.append("--blocking") }
    if let timeout { result += ["--timeout", String(timeout)] }
    result.append("--managed-by-island")
    return result
}

private func replyLine(_ text: String) -> Data { Data((text + "\n").utf8) }

private func jsonObject(_ data: Data?) -> NSDictionary? {
    data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
}

// MARK: Helpers for waiting

/// Polls until `condition` holds or `seconds` pass; never waits longer.
private func eventually(within seconds: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        usleep(2_000)
    }
    return condition()
}

/// Runs `work` on a thread of its own and waits at most `seconds` for it.
private func finishes(within seconds: TimeInterval = 5, _ work: @escaping @Sendable () -> Void) -> Bool {
    let done = DispatchSemaphore(value: 0)
    Thread {
        work()
        done.signal()
    }.start()
    return done.wait(timeout: .now() + seconds) == .success
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?
    var value: T? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

// MARK: Running the helper

private struct Outcome {
    var stdout: Data?
    var exitCode: Int32
    var seconds: TimeInterval
}

/// Runs the helper on a thread of its own. The environment is empty unless given (the real one may say this very run is Claude's).
/// nil when it had not returned after `limit` seconds: the helper must never hang, so that is a failed test, not a stuck one.
private func runHelper(_ arguments: [String], stdin: Data = permissionPayload, margin: TimeInterval = 5,
                       environment: [String: String] = [:], parentPID: Int32 = getppid(),
                       connect: @escaping @Sendable (String) -> AgentClientConnection? = { AgentHookRunner.connectToSocket($0) },
                       within limit: TimeInterval = 15) -> Outcome? {
    let box = Box<Outcome>()
    let done = DispatchSemaphore(value: 0)
    Thread {
        let start = Date()
        let result = AgentHookRunner.run(arguments: arguments, stdin: stdin, parentPID: parentPID, margin: margin,
                                         environment: environment, connect: connect)
        box.value = Outcome(stdout: result.stdout, exitCode: result.exitCode, seconds: Date().timeIntervalSince(start))
        done.signal()
    }.start()
    guard done.wait(timeout: .now() + limit) == .success else { return nil }
    return box.value
}

/// The one thing every failure has in common: nothing printed, and an exit code of 0 (never 2, which would block the tool).
private func expectFailsOpen(_ outcome: Outcome?, _ what: String = "", sourceLocation: SourceLocation = #_sourceLocation) {
    guard let outcome else {
        Issue.record("the helper did not return \(what)", sourceLocation: sourceLocation)
        return
    }
    #expect(outcome.stdout == nil, "no output \(what)", sourceLocation: sourceLocation)
    #expect(outcome.exitCode == 0, "exit 0 \(what)", sourceLocation: sourceLocation)
}

// MARK: A real Island

/// A real server in its own short folder under /tmp, answering as told. Notes what it got. `finish()` stops it and removes the folder.
private final class Island: @unchecked Sendable {
    enum Answer {
        /// The request stays waiting; the connection stays open.
        case none
        case reply(AgentWireReply)
        case replyAfter(TimeInterval, AgentWireReply)
    }

    /// What the server's callbacks note. They hold this, not the Island: they may run after the test is over.
    private final class Notes: @unchecked Sendable {
        let lock = NSLock()
        var received: [AgentWireMessage] = []
        var closed: [AgentConnectionID] = []
        var results: [Bool] = []
        func noteResult(_ written: Bool) { lock.withLock { results.append(written) } }
    }

    let folder: String
    let socket: URL
    let server: AgentSocketServer
    private let notes = Notes()

    var path: String { socket.path }
    var messages: [AgentWireMessage] { notes.lock.withLock { notes.received } }
    var closes: [AgentConnectionID] { notes.lock.withLock { notes.closed } }
    /// For each reply the server wrote: whether the connection was still open to take it.
    var replyResults: [Bool] { notes.lock.withLock { notes.results } }

    init(answer: @escaping @Sendable (AgentWireMessage) -> Answer = { _ in .none }) throws {
        folder = "/tmp/isl-" + UUID().uuidString.prefix(8).lowercased()
        socket = URL(fileURLWithPath: folder + "/s")
        let server = AgentSocketServer(socketURL: socket)
        self.server = server
        let notes = notes
        server.onMessage = { [weak server] id, message in
            notes.lock.withLock { notes.received.append(message) }
            switch answer(message) {
            case .none:
                break
            case .reply(let reply):
                notes.noteResult(server?.reply(reply, to: id) ?? false)
            case .replyAfter(let delay, let reply):
                Thread {
                    Thread.sleep(forTimeInterval: delay)
                    notes.noteResult(server?.reply(reply, to: id) ?? false)
                }.start()
            }
        }
        server.onClose = { id in notes.lock.withLock { notes.closed.append(id) } }
        try server.start()
    }

    /// After runs that must have sent nothing (beyond the events in `earlier`, already arrived): two more runs do send, one after
    /// the other, and they are the only messages that came after `earlier`. A line a wrong run had sent before them would be
    /// ahead of them in the server's queue of waiting connections, so it would be seen by the time the second marker has arrived.
    func expectOnlyAMarkerArrives(after earlier: [String] = [], sourceLocation: SourceLocation = #_sourceLocation) {
        for marker in ["Marker", "Marker2"] {
            let outcome = runHelper(arguments(path, event: marker, blocking: false))
            expectFailsOpen(outcome, "for \(marker)", sourceLocation: sourceLocation)
            #expect(eventually { messages.contains { $0.hookEvent == marker } }, "\(marker) never arrived", sourceLocation: sourceLocation)
        }
        let server = server
        #expect(finishes { server.waitForScheduledCallbacks() }, "the server's queue is stuck", sourceLocation: sourceLocation)
        #expect(messages.map(\.hookEvent) == earlier + ["Marker", "Marker2"], "something else was sent: \(messages.map(\.hookEvent))", sourceLocation: sourceLocation)
    }

    func finish() {
        let server = server
        #expect(finishes { server.stop() }, "stop() did not return")
        try? FileManager.default.removeItem(atPath: folder)
    }
}

// MARK: A fake Island made of plain system calls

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

/// The first line a peer sends (with its newline), or what came before it ended or `seconds` passed; nil when nothing came.
private func readLine(from fd: Int32, within seconds: TimeInterval = 5) -> Data? {
    let deadline = Date().addingTimeInterval(seconds)
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while Date() < deadline {
        var wanted = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        _ = poll(&wanted, 1, 50)
        guard wanted.revents != 0 else { continue }
        let count = read(fd, &buffer, buffer.count)
        if count > 0 {
            data.append(contentsOf: buffer[0..<count])
            if data.contains(newline) { return data }
        } else if count == 0 || errno != EINTR {
            break
        }
    }
    return data.isEmpty ? nil : data
}

/// Whether the peer shut its end down (read says end of file) within `seconds`.
private func endOfFileSeen(on fd: Int32, within seconds: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while Date() < deadline {
        var wanted = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        _ = poll(&wanted, 1, 20)
        guard wanted.revents != 0 else { continue }
        let count = read(fd, &buffer, buffer.count)
        if count == 0 { return true }
        if count < 0, errno != EINTR { return true }
    }
    return false
}

private func writeAll(_ data: Data, to fd: Int32) {
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < raw.count {
            let count = write(fd, base + offset, raw.count - offset)
            if count > 0 { offset += count } else if count < 0, errno == EINTR { continue } else { return }
        }
    }
}

/// A socket server made of plain system calls, for the answers AgentSocketServer would never give (garbage, half a line, an
/// answer before it was asked). Each accepted connection is handled, on a thread of its own, by `handler`, which must be bounded.
private final class FakeIsland: @unchecked Sendable {
    let folder: String
    let path: String
    private let listener: Int32
    private let lock = NSLock()
    private var stopping = false
    private let acceptLoopEnded = DispatchSemaphore(value: 0)

    init(handler: @escaping @Sendable (Int32) -> Void) throws {
        folder = "/tmp/isl-" + UUID().uuidString.prefix(8).lowercased()
        path = folder + "/s"
        try #require(mkdir(folder, 0o700) == 0, "mkdir: errno \(errno)")
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        // A connection takes this over from the listener; setting it on the connection itself fails once the peer has gone,
        // and a write to a peer that has gone must fail, not kill the test run with SIGPIPE.
        var on: Int32 = 1
        try #require(setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0)
        try #require(withSocketAddress(path) { bind(fd, $0, $1) } == 0, "bind: errno \(errno)")
        try #require(listen(fd, 16) == 0)
        listener = fd
        Thread { [self] in
            while !lock.withLock({ stopping }) {
                var wanted = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&wanted, 1, 50) > 0 else { continue }
                let client = accept(fd, nil, nil)
                guard client >= 0 else { continue }
                Thread {
                    handler(client)
                    close(client)
                }.start()
            }
            acceptLoopEnded.signal()
        }.start()
    }

    func finish() {
        lock.withLock { stopping = true }
        _ = acceptLoopEnded.wait(timeout: .now() + 2)
        close(listener)
        try? FileManager.default.removeItem(atPath: folder)
    }
}

// MARK: A fake connection

/// A connection that remembers what was asked of it, for the numbers that real time would make slow to see.
private final class FakeConnection: AgentClientConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var sentLines: [Data] = []
    private var readTimeouts: [TimeInterval] = []
    private let sendWorks: Bool
    private let reply: Data?

    init(sendWorks: Bool = true, reply: Data? = nil) {
        self.sendWorks = sendWorks
        self.reply = reply
    }

    var sent: [Data] { lock.withLock { sentLines } }
    var reads: [TimeInterval] { lock.withLock { readTimeouts } }

    func send(_ line: Data) -> Bool {
        lock.withLock { sentLines.append(line) }
        return sendWorks
    }

    func readLine(timeout: TimeInterval) -> Data? {
        lock.withLock { readTimeouts.append(timeout) }
        return reply
    }
}

// MARK: Claude's decision JSON

@Test(.timeLimit(.minutes(1))) func aBlockingEventPrintsClaudesDecisionJsonForAnAllow() throws {
    let island = try Island { _ in .reply(AgentWireReply(decision: "allow")) }
    defer { island.finish() }

    let outcome = try #require(runHelper(arguments(island.path)), "the helper did not return")
    #expect(outcome.stdout == allowJSON, "exactly Claude's allow JSON and nothing else: \(String(decoding: outcome.stdout ?? Data(), as: UTF8.self))")
    #expect(outcome.exitCode == 0)

    // And what Island was sent: the hook's own bytes, the event, and the helper's own facts.
    let sent = try #require(island.messages.first)
    #expect(island.messages.count == 1)
    #expect(sent.hookEvent == "PermissionRequest")
    #expect(sent.payload == permissionPayload, "the payload travels untouched")
    #expect(sent.blocking)
    #expect(sent.timeoutSeconds == 600)
    #expect(sent.attended, "an environment that says nothing means a person is there")
    #expect(sent.terminalBundleID == ProcessAncestry.terminalBundleID(startingAt: getppid()), "found from the helper's own parent")
}

@Test(.timeLimit(.minutes(1))) func theTerminalIsFoundFromTheParentProcessItIsGiven() throws {
    // pid 0 is no process of anyone's: nothing is found there, whatever app this test run happens to sit in.
    let island = try Island()
    defer { island.finish() }
    expectFailsOpen(runHelper(arguments(island.path, event: "Stop", blocking: false), parentPID: 0))
    #expect(eventually { island.messages.count == 1 })
    #expect(island.messages.first?.terminalBundleID == nil)
}

@Test(.timeLimit(.minutes(1))) func aDenyPrintsTheDenyJsonWithItsMessage() throws {
    let island = try Island { _ in .reply(AgentWireReply(decision: "deny", message: "Not now \"please\"\nthanks")) }
    defer { island.finish() }

    let outcome = try #require(runHelper(arguments(island.path)), "the helper did not return")
    #expect(outcome.exitCode == 0)
    let expected: NSDictionary = ["hookSpecificOutput": [
        "hookEventName": "PermissionRequest",
        "decision": ["behavior": "deny", "message": "Not now \"please\"\nthanks"],
    ]]
    #expect(jsonObject(outcome.stdout)?.isEqual(to: expected) == true, "got \(String(decoding: outcome.stdout ?? Data(), as: UTF8.self))")
    #expect(!(outcome.stdout?.contains(newline) ?? true), "one line, no extra text after it")

    // A deny with no message is a plain deny.
    let bare = try Island { _ in .reply(AgentWireReply(decision: "deny")) }
    defer { bare.finish() }
    let plain = try #require(runHelper(arguments(bare.path)), "the helper did not return")
    #expect(plain.stdout == Data(#"{"hookSpecificOutput":{"decision":{"behavior":"deny"},"hookEventName":"PermissionRequest"}}"#.utf8))
}

@Test(.timeLimit(.minutes(1))) func anAnswerPrintsTheAllowJsonWithUpdatedInputBuiltFromTheOriginalPayload() throws {
    let island = try Island { _ in .reply(AgentWireReply(decision: "answer", answer: "Blue")) }
    defer { island.finish() }

    let outcome = try #require(runHelper(arguments(island.path), stdin: questionPayload), "the helper did not return")
    #expect(outcome.exitCode == 0)
    let original = try #require(try JSONSerialization.jsonObject(with: questionPayload) as? [String: Any])
    var updated = try #require(original["tool_input"] as? [String: Any])
    updated["answers"] = ["Which colour?": "Blue"]
    let expected: NSDictionary = ["hookSpecificOutput": [
        "hookEventName": "PermissionRequest",
        "decision": ["behavior": "allow", "updatedInput": updated],
    ]]
    #expect(jsonObject(outcome.stdout)?.isEqual(to: expected) == true, "got \(String(decoding: outcome.stdout ?? Data(), as: UTF8.self))")
    let printed = String(decoding: outcome.stdout ?? Data(), as: UTF8.self)
    #expect(printed.contains("keep me"), "the rest of the original tool input is carried over")
}

@Test(.timeLimit(.minutes(1))) func aQuestionNeverGetsAnAllowOrAnAnswerThatIsNotOneOfItsOptions() throws {
    for reply in [AgentWireReply(decision: "allow"), AgentWireReply(decision: "deny", message: "no"),
                  AgentWireReply(decision: "answer", answer: "Green"), AgentWireReply(decision: "answer", answer: "blue"),
                  AgentWireReply(decision: "answer"), AgentWireReply(decision: "answer", answer: "")] {
        let island = try Island { _ in .reply(reply) }
        defer { island.finish() }
        expectFailsOpen(runHelper(arguments(island.path), stdin: questionPayload), "for \(reply)")
    }
}

@Test(.timeLimit(.minutes(1))) func anAnswerToAPermissionRequestPrintsNothing() throws {
    let island = try Island { _ in .reply(AgentWireReply(decision: "answer", answer: "Blue")) }
    defer { island.finish() }
    expectFailsOpen(runHelper(arguments(island.path), stdin: permissionPayload))
}

@Test(.timeLimit(.minutes(1))) func anAllowForAPayloadThatIsNotARequestPrintsNothing() throws {
    // Island said allow, but what the helper holds is not a request Island would have made a card for: it never decides one.
    let island = try Island { _ in .reply(AgentWireReply(decision: "allow")) }
    defer { island.finish() }
    expectFailsOpen(runHelper(arguments(island.path), stdin: Data("this is not json".utf8)), "for a payload that is not JSON")
    expectFailsOpen(runHelper(arguments(island.path), stdin: Data(#"{"tool_name":"Bash"}"#.utf8)), "for a payload with no session")
    expectFailsOpen(runHelper(arguments(island.path, event: "Stop"), stdin: permissionPayload), "for an event that is not a request")
}

@Test(.timeLimit(.minutes(1))) func aNoneReplyPrintsNothingAndExitsZero() throws {
    let island = try Island { _ in .reply(AgentWireReply(decision: "none")) }
    defer { island.finish() }
    let outcome = runHelper(arguments(island.path))
    expectFailsOpen(outcome)
    #expect((outcome?.seconds ?? 99) < 8, "the answer ended the wait at once")
    #expect(island.messages.count == 1, "it did ask")
}

// MARK: The attended flag

@Test(.timeLimit(.minutes(1))) func unattendedIsTrueExactlyWhenTheEnvironmentSaysSdkCliOrNotAttended() throws {
    let island = try Island()
    defer { island.finish() }
    let cases: [(environment: [String: String], attended: Bool)] = [
        ([:], true),
        (["CLAUDE_CODE_ENTRYPOINT": "sdk-cli"], false),
        (["CLAUDE_CODE_SESSION_ATTENDED": "0"], false),
        (["CLAUDE_CODE_ENTRYPOINT": "sdk-cli", "CLAUDE_CODE_SESSION_ATTENDED": "0"], false),
        (["CLAUDE_CODE_ENTRYPOINT": "sdk-cli", "CLAUDE_CODE_SESSION_ATTENDED": "1"], false),
        (["CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_SESSION_ATTENDED": "0"], false),
        (["CLAUDE_CODE_ENTRYPOINT": "cli"], true),
        (["CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_SESSION_ATTENDED": "1"], true),
        (["CLAUDE_CODE_SESSION_ATTENDED": "1"], true),
        (["CLAUDE_CODE_SESSION_ATTENDED": ""], true),
        (["CLAUDE_CODE_ENTRYPOINT": ""], true),
        (["CLAUDE_CODE_ENTRYPOINT": "SDK-CLI"], true),
        (["CLAUDE_CODE_ENTRYPOINT": "sdk-cli-extra"], true),
        (["HOME": "/Users/x", "PATH": "/usr/bin"], true),
    ]
    for (index, item) in cases.enumerated() {
        expectFailsOpen(runHelper(arguments(island.path, event: "Stop", blocking: false), environment: item.environment), "for \(item.environment)")
        #expect(eventually { island.messages.count == index + 1 }, "the message for \(item.environment) never arrived")
        guard island.messages.count == index + 1 else { return }
        #expect(island.messages[index].attended == item.attended, "\(item.environment) should be \(item.attended ? "attended" : "unattended")")
    }
}

// MARK: Blocking and reporting

@Test(.timeLimit(.minutes(1))) func aReportingEventSendsAndExitsAtOnceWithoutWaiting() throws {
    // The server never answers and never closes. A helper that waited would wait until the timeout.
    let island = try Island()
    defer { island.finish() }

    let outcome = try #require(runHelper(arguments(island.path, event: "Stop", blocking: false), within: 10), "the helper kept waiting")
    #expect(outcome.stdout == nil && outcome.exitCode == 0)
    // Waiting for the timeout would take 595 s, which `within: 10` has already failed; this is only a loose sanity bound.
    #expect(outcome.seconds < 5, "took \(outcome.seconds) s")
    #expect(eventually { island.messages.count == 1 }, "the line arrived although the helper had already left")
    let sent = try #require(island.messages.first)
    #expect(sent.hookEvent == "Stop")
    #expect(sent.payload == permissionPayload)
    #expect(!sent.blocking, "it says nobody waits for an answer")
    #expect(sent.timeoutSeconds == 600, "the default timeout is the one Connect writes")
}

@Test(.timeLimit(.minutes(1))) func aReportingEventIgnoresAnAnswerEvenWhenOneIsGiven() throws {
    // Without --blocking the helper does not wait, so a request sent that way prints nothing, whatever Island would have said.
    let island = try Island { _ in .reply(AgentWireReply(decision: "allow")) }
    defer { island.finish() }
    expectFailsOpen(runHelper(arguments(island.path, event: "PermissionRequest", blocking: false)))
}

@Test(.timeLimit(.minutes(1))) func theWaitIsTheTimeoutMinusTheMargin() throws {
    func readTimeout(_ arguments: [String], margin: TimeInterval = 5) -> TimeInterval? {
        let fake = FakeConnection(reply: nil)
        let outcome = runHelper(arguments, margin: margin, connect: { _ in fake })
        expectFailsOpen(outcome)
        #expect(fake.sent.count == 1, "one line was sent")
        #expect(fake.reads.count <= 1)
        return fake.reads.first
    }
    #expect(readTimeout(arguments("/x", timeout: 600)) == 595)
    #expect(readTimeout(arguments("/x", timeout: nil)) == 595, "the default timeout is 600")
    #expect(readTimeout(arguments("/x", timeout: 2), margin: 1) == 1)
    #expect(readTimeout(arguments("/x", timeout: 30), margin: 10) == 20)
    #expect(readTimeout(arguments("/x", timeout: 3)) == 1, "no longer than the margin: one second at most")
    #expect(readTimeout(arguments("/x", timeout: 5)) == 1, "equal to the margin: one second at most")
    #expect(readTimeout(arguments("/x", timeout: 1), margin: 5) == 1)
    #expect(readTimeout(arguments("/x", event: "Stop", blocking: false)) == nil, "a reporting event never reads")
}

@Test(.timeLimit(.minutes(1))) func theLineSentIsTheWireMessageAndTheSocketPathIsTheOneGiven() throws {
    let fake = FakeConnection(reply: Data(#"{"decision":"allow"}"#.utf8) + Data([newline]))
    let asked = Box<String>()
    let outcome = try #require(runHelper(arguments("/some/where/s", timeout: 90), margin: 5,
                                         environment: ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli"], parentPID: 0,
                                         connect: { path in asked.value = path; return fake }))
    #expect(asked.value == "/some/where/s")
    #expect(outcome.stdout == allowJSON)
    let line = try #require(fake.sent.first)
    #expect(line.last == newline && line.dropLast().contains(newline) == false, "one line")
    let message = try #require(AgentWire.decode(AgentWireMessage.self, from: line))
    #expect(message == AgentWireMessage(hookEvent: "PermissionRequest", payload: permissionPayload, terminalBundleID: nil,
                                        blocking: true, timeoutSeconds: 90, attended: false))
    #expect(fake.reads == [85])
}

@Test(.timeLimit(.minutes(1))) func aServerThatNeverAnswersEndsBeforeTheTimeoutMinusTheMarginWithNoOutput() throws {
    let island = try Island()
    defer { island.finish() }

    let outcome = try #require(runHelper(arguments(island.path, timeout: 2), margin: 1, within: 10), "the helper kept waiting")
    #expect(outcome.stdout == nil && outcome.exitCode == 0)
    // The lower bound is firm (it really waited). The exact wait, 1 s and not the whole 2, is pinned without a clock by
    // theWaitIsTheTimeoutMinusTheMargin; a real-time check of "not the whole timeout" is the next test, with a timeout long
    // enough for `within:` to tell. Here the upper bound is only a loose sanity bound.
    #expect(outcome.seconds >= 0.9, "it gave up after \(outcome.seconds) s: before the timeout minus the margin")
    #expect(outcome.seconds < 5, "it gave up after \(outcome.seconds) s")
    #expect(island.messages.count == 1, "it did ask, and waited with the connection open")
    // Giving up hangs up, which is how Island learns the request is over.
    #expect(eventually { island.closes.count == 1 }, "the connection was closed when the helper gave up")
}

@Test(.timeLimit(.minutes(1))) func aTimeoutThatIsNoLongerThanTheMarginWaitsAboutOneSecond() throws {
    // The hook's timeout is 12 s and the margin 13: the helper waits 1 s. A helper that waited the timeout (12 s) or the
    // default 595 s has not returned after 6 s, which fails the #require; no tight upper bound is needed.
    let island = try Island()
    defer { island.finish() }
    let outcome = try #require(runHelper(arguments(island.path, timeout: 12), margin: 13, within: 6), "the helper kept waiting")
    #expect(outcome.stdout == nil && outcome.exitCode == 0)
    #expect(outcome.seconds >= 0.9, "waited only \(outcome.seconds) s")
}

@Test(.timeLimit(.minutes(1))) func theMarginIsTakenOffALongTimeoutInRealTime() throws {
    // Timeout 12 s, margin 11 s: the helper waits 1 s. One that ignored the margin would wait 12 s and not be back after 6 s.
    let island = try Island()
    defer { island.finish() }
    let outcome = try #require(runHelper(arguments(island.path, timeout: 12), margin: 11, within: 6), "the helper kept waiting")
    #expect(outcome.stdout == nil && outcome.exitCode == 0)
    #expect(outcome.seconds >= 0.9, "waited only \(outcome.seconds) s")
}

@Test(.timeLimit(.minutes(1))) func aSlowAnswerStillArrivesBecauseTheHelperNeverHalfCloses() throws {
    // Island answers after 0.8 s. A helper that had shut down its sending side would have been taken for gone, and the server
    // would have closed the connection at once: the reply would be refused (false) and nothing printed.
    let island = try Island { _ in .replyAfter(0.8, AgentWireReply(decision: "allow")) }
    defer { island.finish() }
    let outcome = try #require(runHelper(arguments(island.path)), "the helper did not return")
    #expect(outcome.stdout == allowJSON)
    #expect(eventually { island.replyResults == [true] }, "the connection was still open to take the answer: \(island.replyResults)")
    #expect(outcome.seconds >= 0.7, "it really waited (\(outcome.seconds) s)")
}

@Test(.timeLimit(.minutes(1))) func theConnectionStaysOpenForTheWholeWaitForAnAnswer() throws {
    // Seen from the server's side with plain system calls: after the line, no end of file comes while the helper waits.
    let sawEnd = Box<Bool>()
    let island = try FakeIsland { fd in
        guard readLine(from: fd) != nil else { return }
        sawEnd.value = endOfFileSeen(on: fd, within: 1)
        writeAll(replyLine(#"{"decision":"allow"}"#), to: fd)
        _ = endOfFileSeen(on: fd, within: 3)
    }
    defer { island.finish() }
    let outcome = try #require(runHelper(arguments(island.path)), "the helper did not return")
    #expect(sawEnd.value == false, "the helper held its connection open while it waited")
    #expect(outcome.stdout == allowJSON)
}

// MARK: Garbled, unknown and cut-off replies

@Test(.timeLimit(.minutes(2))) func aGarbledReplyPrintsNothing() throws {
    var utf16 = try #require(#"{"decision":"allow"}"#.data(using: .utf16LittleEndian))
    utf16.append(newline)
    var withNUL = replyLine(#"{"decision":"allow"}"#)
    withNUL.insert(0, at: withNUL.startIndex + 5)
    let tooLong = Data(#"{"decision":"deny","message":""#.utf8) + Data(repeating: UInt8(ascii: "a"), count: AgentLimits.maxMessageBytes) + Data("\"}\n".utf8)
    let deep = Data((String(repeating: "[", count: 1_000) + String(repeating: "]", count: 1_000) + "\n").utf8)
    let garbled: [(String, Data)] = [
        ("not JSON", replyLine("this is not json")),
        ("JSON of another shape", replyLine(#"{"hello":"world"}"#)),
        ("a message, not a reply", replyLine(#"{"hookEvent":"Stop","blocking":false}"#)),
        ("a NUL byte inside", withNUL),
        ("a NUL byte before the newline", Data(#"{"decision":"allow"}"#.utf8) + Data([0, newline])),
        ("UTF-16", utf16),
        ("too long", tooLong),
        ("nested 1,000 deep", deep),
        ("an empty line", Data([newline])),
        ("a decision that is a number", replyLine(#"{"decision":1}"#)),
        ("cut off in the middle", replyLine(#"{"decision":"allo"#)),
        ("an array", replyLine(#"["allow"]"#)),
        ("garbage first, then a good line", replyLine("garbage") + replyLine(#"{"decision":"allow"}"#)),
    ]
    for (what, bytes) in garbled {
        let island = try FakeIsland { fd in
            guard readLine(from: fd) != nil else { return }
            writeAll(bytes, to: fd)
            _ = endOfFileSeen(on: fd, within: 3)
        }
        defer { island.finish() }
        expectFailsOpen(runHelper(arguments(island.path)), "for a reply that is \(what)")
    }
}

@Test(.timeLimit(.minutes(1))) func aReplyCutOffBeforeItsNewlineAndThenClosedPrintsNothing() throws {
    // A whole JSON answer with no end of line, then the connection closes: a crash while writing is not a decision.
    let island = try FakeIsland { fd in
        guard readLine(from: fd) != nil else { return }
        writeAll(Data(#"{"decision":"allow"}"#.utf8), to: fd)
    }
    defer { island.finish() }
    expectFailsOpen(runHelper(arguments(island.path)))
}

@Test(.timeLimit(.minutes(1))) func onlyTheFirstLineOfAReplyCounts() throws {
    let island = try FakeIsland { fd in
        guard readLine(from: fd) != nil else { return }
        writeAll(replyLine(#"{"decision":"allow"}"#) + replyLine(#"{"decision":"deny"}"#) + Data("garbage".utf8), to: fd)
        _ = endOfFileSeen(on: fd, within: 3)
    }
    defer { island.finish() }
    let outcome = try #require(runHelper(arguments(island.path)), "the helper did not return")
    #expect(outcome.stdout == allowJSON)
}

@Test(.timeLimit(.minutes(1))) func anUnknownOrOddDecisionPrintsNothing() throws {
    for reply in [#"{"decision":"maybe"}"#, #"{"decision":"ALLOW"}"#, #"{"decision":"Allow"}"#, #"{"decision":" allow"}"#,
                  #"{"decision":""}"#, #"{"decision":"none"}"#, #"{"decision":"allow ","message":"x"}"#, #"{"decision":"approve"}"#,
                  #"{"decision":"allow\n"}"#] {
        let island = try FakeIsland { fd in
            guard readLine(from: fd) != nil else { return }
            writeAll(replyLine(reply), to: fd)
            _ = endOfFileSeen(on: fd, within: 3)
        }
        defer { island.finish() }
        expectFailsOpen(runHelper(arguments(island.path)), "for \(reply)")
    }
}

@Test(.timeLimit(.minutes(1))) func aServerThatClosesWithoutAnAnswerEndsTheWaitAtOnce() throws {
    let island = try FakeIsland { fd in _ = readLine(from: fd) }       // reads the line, then closes
    defer { island.finish() }
    let outcome = try #require(runHelper(arguments(island.path)), "the helper kept waiting")
    expectFailsOpen(outcome)
    #expect(outcome.seconds < 8, "end of file is an answer of its own: no decision (\(outcome.seconds) s)")
}

@Test(.timeLimit(.minutes(1))) func aServerThatHangsUpBeforeReadingFailsOpenEvenWithAHugePayload() throws {
    // The write meets a closed peer: it must fail quietly (no SIGPIPE, which would end the process), never print, never block.
    let island = try FakeIsland { _ in }
    defer { island.finish() }
    let big = payload(ofSize: 700_000)
    for blocking in [true, false] {
        for _ in 0..<5 {
            expectFailsOpen(runHelper(arguments(island.path, event: "Stop", blocking: blocking), stdin: big, within: 10), "blocking \(blocking)")
        }
    }
}

// MARK: Who the helper talks to

@Test(.timeLimit(.minutes(1))) func aServerWithAForeignUidIsRefusedAndNoMessageIsSent() throws {
    // A fake Island that says "allow" the moment anyone connects, and notes everything it is sent. The user id check is
    // forced to see a stranger: nothing may be sent to it, and its allow must not be printed.
    let heard = Box<Data>()
    let finished = DispatchSemaphore(value: 0)
    let fake = try FakeIsland { fd in
        writeAll(replyLine(#"{"decision":"allow"}"#), to: fd)
        heard.value = readLine(from: fd, within: 3) ?? Data()
        finished.signal()
    }
    defer { fake.finish() }
    let stranger: @Sendable (String) -> AgentClientConnection? = {
        AgentHookRunner.connectToSocket($0, peerUID: { _ in geteuid() + 1 }, ownUID: geteuid(), connectTimeout: 2)
    }
    expectFailsOpen(runHelper(arguments(fake.path), connect: stranger), "for a server of another user")
    #expect(finished.wait(timeout: .now() + 10) == .success, "the fake server's connection ended")
    #expect(heard.value == Data(), "not one byte was sent to it")
}

@Test(.timeLimit(.minutes(1))) func aServerOfTheHelpersOwnUserIsTheOneThatIsTalkedTo() throws {
    // The control for the test above: the very same fake server, with the real check, is asked and answered.
    let heard = Box<Data>()
    let fake = try FakeIsland { fd in
        writeAll(replyLine(#"{"decision":"allow"}"#), to: fd)
        heard.value = readLine(from: fd, within: 3) ?? Data()
        _ = endOfFileSeen(on: fd, within: 3)
    }
    defer { fake.finish() }
    let outcome = try #require(runHelper(arguments(fake.path)), "the helper did not return")
    #expect(outcome.stdout == allowJSON)
    #expect(eventually { (heard.value ?? Data()).count > 0 }, "the line was sent")
}

@Test(.timeLimit(.minutes(1))) func aServerWhoseUserIdCannotBeReadIsRefusedToo() throws {
    let island = try Island { _ in .reply(AgentWireReply(decision: "allow")) }
    defer { island.finish() }
    let unknown: @Sendable (String) -> AgentClientConnection? = {
        AgentHookRunner.connectToSocket($0, peerUID: { _ in nil }, ownUID: geteuid(), connectTimeout: 2)
    }
    expectFailsOpen(runHelper(arguments(island.path), connect: unknown), "for a server whose user cannot be told")
    let foreign: @Sendable (String) -> AgentClientConnection? = {
        AgentHookRunner.connectToSocket($0, peerUID: { _ in geteuid() + 1 }, ownUID: geteuid(), connectTimeout: 2)
    }
    expectFailsOpen(runHelper(arguments(island.path), connect: foreign), "for a server of another user")
    expectFailsOpen(runHelper(arguments(island.path, event: "Stop", blocking: false), connect: foreign), "for a reporting event")
    island.expectOnlyAMarkerArrives()
}

@Test func theServerUserIdIsCheckedWithTheEffectiveUserIdByDefault() throws {
    // The real check on a real socket pair: the peer is this very process, so it passes, and a wrong own id does not.
    let island = try Island()
    defer { island.finish() }
    #expect(AgentHookRunner.connectToSocket(island.path) != nil)
    #expect(AgentHookRunner.connectToSocket(island.path, peerUID: AgentSocketServer.systemPeerUID, ownUID: geteuid(), connectTimeout: 2) != nil)
    #expect(AgentHookRunner.connectToSocket(island.path, peerUID: AgentSocketServer.systemPeerUID, ownUID: geteuid() + 1, connectTimeout: 2) == nil)
}

// MARK: Fail open

@Test(.timeLimit(.minutes(1))) func noSocketFailsOpen() throws {
    let folder = "/tmp/isl-" + UUID().uuidString.prefix(8).lowercased()
    defer { try? FileManager.default.removeItem(atPath: folder) }

    // A file where the socket should be, and a stale socket file with nobody listening, as a crashed Island leaves one.
    try #require(mkdir(folder, 0o700) == 0)
    try Data("not a socket".utf8).write(to: URL(fileURLWithPath: folder + "/plain"))
    let stale = socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(stale >= 0)
    try #require(withSocketAddress(folder + "/stale") { bind(stale, $0, $1) } == 0)
    try #require(listen(stale, 1) == 0)
    close(stale)

    let paths = [
        "/nonexistent", folder + "/nothing-here", "/tmp/isl-nonexistent-folder/s", folder + "/plain", folder + "/stale", folder,
        "/" + String(repeating: "x", count: 200),
    ]
    for path in paths {
        for blocking in [true, false] {
            let outcome = runHelper(arguments(path, event: blocking ? "PermissionRequest" : "Stop", blocking: blocking))
            expectFailsOpen(outcome, "for \(path.prefix(40)), blocking \(blocking)")
            #expect((outcome?.seconds ?? 99) < 8, "it did not wait for \(path.prefix(40))")
        }
    }
}

@Test(.timeLimit(.minutes(1))) func aConnectionThatCannotBeMadeInTimeFailsOpen() throws {
    // A connection that is never made: the connect closure gives up (nil), and the helper does nothing more.
    let outcome = runHelper(arguments("/x"), connect: { _ in nil })
    expectFailsOpen(outcome)
}

@Test(.timeLimit(.minutes(1))) func aSendThatFailsPrintsNothingAndDoesNotWait() throws {
    let fake = FakeConnection(sendWorks: false, reply: Data(#"{"decision":"allow"}"#.utf8) + Data([newline]))
    expectFailsOpen(runHelper(arguments("/x"), connect: { _ in fake }))
    #expect(fake.reads.isEmpty, "with the line not sent, there is nothing to wait for")
}

// MARK: Arguments

@Test(.timeLimit(.minutes(1))) func aMissingOrMalformedArgumentExitsZeroWithNoOutput() throws {
    let island = try Island { _ in .reply(AgentWireReply(decision: "allow")) }
    defer { island.finish() }
    let path = island.path
    let bad: [(String, [String])] = [
        ("no arguments", []),
        ("no socket", ["--event", "PermissionRequest", "--blocking", "--managed-by-island"]),
        ("no event", ["--socket", path, "--blocking", "--managed-by-island"]),
        ("a socket with no value", ["--event", "Stop", "--managed-by-island", "--socket"]),
        ("an event with no value", ["--socket", path, "--event"]),
        ("a socket whose value is the next flag", ["--socket", "--event", "Stop"]),
        ("an event whose value is the next flag", ["--socket", path, "--event", "--blocking"]),
        ("an empty socket", ["--socket", "", "--event", "Stop"]),
        ("an empty event", ["--socket", path, "--event", ""]),
        ("a timeout that is not a number", ["--socket", path, "--event", "Stop", "--timeout", "soon"]),
        ("a timeout with a fraction", ["--socket", path, "--event", "Stop", "--timeout", "2.5"]),
        ("a timeout of zero", ["--socket", path, "--event", "Stop", "--timeout", "0"]),
        ("a negative timeout", ["--socket", path, "--event", "Stop", "--timeout", "-5"]),
        ("a timeout with no value", ["--socket", path, "--event", "Stop", "--timeout"]),
        ("an unknown flag", ["--socket", path, "--event", "Stop", "--bogus"]),
        ("an unknown flag with a value", ["--socket", path, "--event", "Stop", "--verbose", "yes"]),
        ("a stray word", ["--socket", path, "--event", "Stop", "extra"]),
        ("a single dash flag", ["-s", path, "--event", "Stop"]),
        ("a socket given twice", ["--socket", path, "--socket", path, "--event", "Stop"]),
        ("an event given twice", ["--socket", path, "--event", "Stop", "--event", "Stop"]),
        ("a timeout given twice", ["--socket", path, "--event", "Stop", "--timeout", "5", "--timeout", "6"]),
        ("the equals form", ["--socket=" + path, "--event=Stop"]),
    ]
    for (what, arguments) in bad {
        expectFailsOpen(runHelper(arguments), "for \(what)")
    }
    island.expectOnlyAMarkerArrives()
}

@Test(.timeLimit(.minutes(1))) func theMarkerFlagIsNotRequiredAndTheOrderOfArgumentsDoesNotMatter() throws {
    let island = try Island { _ in .reply(AgentWireReply(decision: "allow")) }
    defer { island.finish() }
    let outcome = try #require(runHelper(["--blocking", "--event", "PermissionRequest", "--timeout", "120", "--socket", island.path]))
    #expect(outcome.stdout == allowJSON && outcome.exitCode == 0)
    #expect(island.messages.first?.timeoutSeconds == 120)
}

// MARK: The size of what is sent

/// A valid JSON payload of exactly `size` bytes.
private func payload(ofSize size: Int) -> Data {
    let frame = Data(#"{"session_id":"s1","pad":""}"#.utf8)
    precondition(size >= frame.count)
    return Data(#"{"session_id":"s1","pad":""#.utf8) + Data(repeating: UInt8(ascii: "x"), count: size - frame.count) + Data(#""}"#.utf8)
}

/// The most raw payload bytes a `Stop` line can carry: its base64 inflates it, so it is well under a megabyte.
private func largestPayloadThatFits(_ message: (Int) -> AgentWireMessage) -> Int {
    func fits(_ size: Int) -> Bool { AgentWire.encode(message(size)).count - 1 <= AgentLimits.maxMessageBytes }
    var low = 0
    var high = AgentLimits.maxMessageBytes
    while low < high {
        let middle = (low + high + 1) / 2
        if fits(middle) { low = middle } else { high = middle - 1 }
    }
    return low
}

@Test(.timeLimit(.minutes(1))) func aPayloadTooBigForTheWireSendsNothing() throws {
    let island = try Island { _ in .reply(AgentWireReply(decision: "allow")) }
    defer { island.finish() }

    // 800,000 raw bytes is under a megabyte but base64 makes it about 1.07 MB: the line cannot fit, so nothing is sent.
    let encodedSize = AgentWire.encode(AgentWireMessage(hookEvent: "PermissionRequest", payload: Data(count: 800_000), blocking: true, timeoutSeconds: 600, attended: true)).count
    try #require(encodedSize > AgentLimits.maxMessageBytes, "the fixture really is too big for the wire")
    let tooLong = Data(repeating: UInt8(ascii: "a"), count: AgentLimits.maxMessageBytes + 1)     // what the bounded stdin read hands over
    for blocking in [true, false] {
        let event = blocking ? "PermissionRequest" : "Stop"
        for (what, stdin) in [("800,000 bytes", payload(ofSize: 800_000)), ("a megabyte and a byte", tooLong)] {
            expectFailsOpen(runHelper(arguments(island.path, event: event, blocking: blocking), stdin: stdin, parentPID: 0), "for \(what)")

            // The server would drop such a line anyway, so look at the helper itself: no connection made, nothing written.
            let fake = FakeConnection(reply: Data(#"{"decision":"allow"}"#.utf8) + Data([newline]))
            let connections = Box<Int>()
            expectFailsOpen(runHelper(arguments(island.path, event: event, blocking: blocking), stdin: stdin, parentPID: 0,
                                      connect: { _ in connections.value = (connections.value ?? 0) + 1; return fake }), "for \(what)")
            #expect(fake.sent.isEmpty && connections.value == nil, "for \(what), blocking \(blocking): nothing was sent and no connection was made")
        }
    }
    island.expectOnlyAMarkerArrives()
}

@Test(.timeLimit(.minutes(1))) func theLargestPayloadThatFitsOnTheWireIsSentAndOneByteMoreIsNot() throws {
    let message = { (size: Int) in
        AgentWireMessage(hookEvent: "Stop", payload: Data(count: size), terminalBundleID: nil, blocking: false, timeoutSeconds: 600, attended: true)
    }
    let largest = largestPayloadThatFits(message)
    #expect(largest > 700_000 && largest < 790_000, "base64 makes the raw limit about three quarters of a megabyte (got \(largest))")

    let island = try Island()
    defer { island.finish() }
    let fits = payload(ofSize: largest)
    expectFailsOpen(runHelper(arguments(island.path, event: "Stop", blocking: false), stdin: fits, parentPID: 0, within: 30), "for the largest payload")
    #expect(eventually { island.messages.count == 1 }, "the largest payload that fits arrived")
    #expect(island.messages.first?.payload == fits, "whole")

    expectFailsOpen(runHelper(arguments(island.path, event: "Stop", blocking: false), stdin: payload(ofSize: largest + 1), parentPID: 0, within: 30), "for one byte more")
    island.expectOnlyAMarkerArrives(after: ["Stop"])
}

// MARK: Reading standard input

private func descriptor(holding data: Data, in directory: URL) throws -> Int32 {
    let url = directory.appendingPathComponent(UUID().uuidString)
    try data.write(to: url)
    let fd = open(url.path, O_RDONLY)
    try #require(fd >= 0)
    return fd
}

@Test func standardInputIsReadWholeUpToTheLimitAndNoFurther() throws {
    let directory = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let limit = AgentLimits.maxMessageBytes + 1

    func input(_ data: Data, limit: Int = limit) throws -> Data {
        let fd = try descriptor(holding: data, in: directory)
        defer { close(fd) }
        return AgentHookRunner.readInput(from: fd, limit: limit)
    }
    #expect(try input(Data()) == Data())
    #expect(try input(Data("{}\n".utf8)) == Data("{}\n".utf8))
    let big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    #expect(try input(Data(big.prefix(limit - 1))).count == limit - 1)
    #expect(try input(Data(big.prefix(limit))) == Data(big.prefix(limit)))
    #expect(try input(big) == Data(big.prefix(limit)), "three megabytes in, a megabyte and a byte out: never more")
    #expect(try input(big, limit: 10) == Data(big.prefix(10)))

    // The default limit is the wire's, plus one byte so that "too long" can be told from "exactly the limit".
    let fd = try descriptor(holding: big, in: directory)
    defer { close(fd) }
    #expect(AgentHookRunner.readInput(from: fd).count == AgentLimits.maxMessageBytes + 1)
}

@Test func standardInputFromAPipeIsReadUntilItEnds() throws {
    var ends: [Int32] = [-1, -1]
    try #require(pipe(&ends) == 0)
    defer { close(ends[0]) }
    let text = Data(String(repeating: "pipe ", count: 2_000).utf8)
    writeAll(text, to: ends[1])
    close(ends[1])
    #expect(AgentHookRunner.readInput(from: ends[0]) == text)

    // A descriptor that cannot be read gives nothing, not a crash.
    #expect(AgentHookRunner.readInput(from: -1) == Data())
}
