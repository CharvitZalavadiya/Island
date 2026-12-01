import AppKit
import Darwin
import Foundation
import Observation
import IslandCore

/// How Island stands with Claude Code, for the Agents tab.
enum AgentConnectionState: Equatable {
    /// Claude Code's settings hold none of Island's hooks (or there is no settings file).
    case notConnected
    /// Every hook is there, written for this copy of Island.
    case connected
    /// Island's hooks are there, but not as this copy would write them (the app moved, say). Connect repairs them.
    case needsRepair(String)
    /// Agents cannot work now, whatever the settings say: the socket could not be opened, or the helper is missing.
    case unavailable(String)
}

/// Why Connect or Disconnect left Claude Code's settings file as it was, in words for the person.
enum AgentsConnectError: LocalizedError, Equatable {
    case repeatedKey
    case notJSON
    case unexpectedShape
    /// The settings file is a link to a file that is not there: writing would replace the link with a plain file.
    case brokenLink
    case helperMissing
    /// The socket could not be opened (the reason, as the tab shows it): nothing could answer, so Connect refuses.
    case agentsOff(String)
    case couldNotRead(String)
    case couldNotBackUp(String)
    case couldNotWrite(String)

    init(_ error: ClaudeSettingsError) {
        switch error {
        case .duplicateKeys: self = .repeatedKey
        case .notJSONObject: self = .notJSON
        case .unexpectedShape: self = .unexpectedShape
        }
    }

    var errorDescription: String? {
        switch self {
        case .repeatedKey: "This file has a repeated key, so Island will not change it. Fix it by hand, then try again."
        case .notJSON: "This file is not valid JSON, so Island will not change it."
        case .unexpectedShape: "The hooks in this file are not in the usual shape, so Island will not change it."
        case .brokenLink: "This file is a link to a file that is not there, so Island will not change it."
        case .helperMissing: "Island's helper is missing, so Island cannot connect. Reinstall Island, then try again."
        case .agentsOff(let reason): reason
        case .couldNotRead(let reason): "Island could not read this file, so it changed nothing: \(reason)"
        case .couldNotBackUp(let reason): "Island could not make a backup of this file, so it changed nothing: \(reason)"
        case .couldNotWrite(let reason): "Island could not write this file: \(reason)"
        }
    }
}

/// Island's end of the helper's socket, as the controller uses it. `AgentSocketServer` is the real one.
@MainActor
protocol AgentServing: AnyObject {
    /// Called on the server's own queue, never on the main thread: once for each connection's message.
    var onMessage: (@Sendable (AgentConnectionID, AgentWireMessage) -> Void)? { get set }
    /// Called on the server's own queue: once for each connection when it ends, after its message.
    var onClose: (@Sendable (AgentConnectionID) -> Void)? { get set }
    func start() throws
    /// Closes every connection: each waiting helper gives up and its agent asks in the terminal.
    func stop()
    /// Writes one reply line to that connection and closes it. False when the connection is gone (nothing was written).
    @discardableResult func reply(_ r: AgentWireReply, to id: AgentConnectionID) -> Bool
}

extension AgentSocketServer: AgentServing {}

/// Agents: Claude Code's requests and finished turns, in the island's banner and the Agents tab.
///
/// HOW AN ANSWER STAYS WITH ITS REQUEST. Every request arrives on a connection of its own, and its card keeps that
/// connection's id. An answer is written to exactly that connection and to nothing else, and only from `allow`, `deny` or
/// `answer`, which run only on the person's click. Right after, the card leaves the inbox, so a second click (or a click that
/// comes after the request ended elsewhere) finds nothing and sends nothing: one request, at most one answer. Island never
/// decides on its own: a request it shows waits for the person until it is answered, ended in the terminal, or expires.
///
/// HOW NOTHING IS LEFT WAITING. A helper whose request makes no card (a `claude -p` run, an event Island does not use, a
/// payload it cannot read), and a helper whose card went for another reason (the tool ran after a Yes in the terminal, the
/// turn ended, ten minutes passed), is told "none" at once: no decision, so its agent asks in the terminal as usual. When
/// Island quits, stopping the server closes every connection, which says the same.
@Observable
@MainActor
final class AgentsController {
    /// While Mission Control is up a banner waits: tried again this often, at most this many times, then shown anyway.
    static let retryInterval = AlertScheduler.retryInterval
    static let maxRetries = AlertScheduler.maxRetries
    /// How often waiting requests are checked for their ten minutes.
    static let expiryInterval: TimeInterval = 60
    static let denyMessage = "Denied from Island"
    static let helperMissing = "Island's helper is missing"

    // MARK: What the views show

    /// Requests that wait for the person, oldest first (the Agents tab's list).
    private(set) var pending: [AgentCard] = []
    /// Finished turns, newest first.
    private(set) var recent: [AgentCard] = []
    private(set) var connection: AgentConnectionState = .notConnected

    // MARK: Parts

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let server: AgentServing
    @ObservationIgnored private let settingsFile: URL
    @ObservationIgnored private let helperPath: String?
    @ObservationIgnored private let socketPath: String
    @ObservationIgnored private let apps: AgentAppSwitching
    @ObservationIgnored private let label: (AgentSessionInfo) -> String
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let schedule: AlertScheduler.Schedule
    @ObservationIgnored private let isMissionControlActive: () -> Bool
    /// Whether a calendar alert is on screen: an agent banner never covers it (it waits, as for Mission Control).
    @ObservationIgnored private let isCalendarAlertShowing: () -> Bool

    /// Sees the private temp file of each write of Claude Code's settings the moment it exists, before a byte is written
    /// (`writePrivately`'s `onTempCreated`). nil in the app; tests set it to check that Connect and Disconnect write that way.
    @ObservationIgnored var onSettingsTempCreated: ((URL) -> Void)?

    @ObservationIgnored private var inbox = AgentInbox()
    @ObservationIgnored private var isRunning = false
    /// Counts the starts, so a message that was on its way to the main thread before a `shutdown` is dropped after it.
    @ObservationIgnored private var generation = 0
    /// Why the server could not start, as the person reads it.
    @ObservationIgnored private var serverProblem: String?
    @ObservationIgnored private var cancelExpiry: (() -> Void)?

    // MARK: The banner's state

    private enum Banner: Equatable {
        case request(cardID: String)
        case finished(AgentCard)
    }

    /// What the island's banner shows now.
    @ObservationIgnored private var banner: Banner?
    /// Pending cards that have had their banner, so none is shown twice.
    @ObservationIgnored private var shownCardIDs: Set<String> = []
    /// Finished turns waiting for the banner, oldest first.
    @ObservationIgnored private var finishedQueue: [AgentCard] = []
    @ObservationIgnored private var cancelCountdown: (() -> Void)?
    @ObservationIgnored private var cancelRetry: (() -> Void)?
    @ObservationIgnored private var retries = 0
    /// A short chime, played once when a request's banner comes up (the app passes the real one; tests pass their own).
    @ObservationIgnored private let playAttentionSound: () -> Void

    /// `settingsFile` is Claude Code's settings file (`ClaudeSettingsLocation.settingsURL`); `helperPath` is nil when the
    /// helper is missing; `socketPath` is what Connect writes into the hooks. Nothing here touches the Mac until `start()`.
    /// `isCalendarAlertShowing` is the model's calendar alert unless a test gives its own.
    init(
        model: IslandModel, server: AgentServing, settingsFile: URL, helperPath: String?, socketPath: String, apps: AgentAppSwitching,
        label: @escaping (AgentSessionInfo) -> String = { SessionLabel.read(transcriptPath: $0.transcriptPath, cwd: $0.cwd) },
        now: @escaping () -> Date = Date.init,
        schedule: @escaping AlertScheduler.Schedule = { date, action in AlertScheduler.systemSchedule(date, action) },
        isMissionControlActive: @escaping () -> Bool = { MissionControl.isActive() },
        isCalendarAlertShowing: (() -> Bool)? = nil,
        playAttentionSound: @escaping () -> Void = {}
    ) {
        self.model = model
        self.server = server
        self.settingsFile = settingsFile
        self.helperPath = helperPath
        self.socketPath = socketPath
        self.apps = apps
        self.label = label
        self.now = now
        self.schedule = schedule
        self.isMissionControlActive = isMissionControlActive
        self.isCalendarAlertShowing = isCalendarAlertShowing ?? { model.alert != nil }
        self.playAttentionSound = playAttentionSound
    }

    // MARK: Starting and stopping

    /// Opens the socket and starts checking for expired requests. Claude Code's settings are only read here, never written:
    /// only the person's click on Connect writes them. A server that cannot start leaves Agents off, with the reason.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        generation += 1
        let current = generation
        // The server calls these on its own queue. `async` keeps their order (a message is handled before its connection's
        // close) and never waits for the main thread, which may be inside `reply` or `stop` waiting for that queue.
        server.onMessage = { [weak self] id, message in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == current else { return }
                    self.handle(message: message, from: id)
                }
            }
        }
        server.onClose = { [weak self] id in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == current else { return }
                    self.handleClose(id)
                }
            }
        }
        do {
            try server.start()
            serverProblem = nil
        } catch {
            serverProblem = "Agents are off: " + Self.reason(error)
        }
        refreshConnection()
        scheduleExpiry()
    }

    /// Island is quitting. Stopping the server closes every connection, so every waiting hook falls back to its own prompt;
    /// nothing of Agents is left on the island. Safe to call twice.
    func shutdown() {
        server.stop()
        isRunning = false
        cancelExpiry?()
        cancelExpiry = nil
        cancelRetry?()
        cancelRetry = nil
        retries = 0
        cancelCountdown?()
        cancelCountdown = nil
        banner = nil
        shownCardIDs = []
        finishedQueue = []
        inbox = AgentInbox()
        pending = []
        recent = []
        model.dismissAgentBanner()
        model.setAgentPendingCount(0)
    }

    // MARK: What the helper says

    /// One message from the helper, on connection `id` (on the main actor; `start()` hands them over).
    func handle(message: AgentWireMessage, from id: AgentConnectionID) {
        guard isRunning,
              let event = ClaudeCodeAdapter.event(hookEvent: message.hookEvent, payload: message.payload,
                                                  terminalBundleID: message.terminalBundleID, attended: message.attended) else {
            // Nobody sits at it, Island does not use it, or it cannot be read: a helper that waits is let go at once.
            if message.blocking { tellNoDecision(id) }
            return
        }
        let waiting = message.blocking ? id : nil
        let name = mayMakeCard(event, waiting: waiting != nil) ? label(event.session) : ""
        let result = inbox.apply(event, label: name, connection: waiting, frontmostBundleID: apps.frontmostBundleID, at: now())
        // A card that went while its hook still waits (a Yes in the terminal does not end the hook): let it go too.
        for card in result.cleared {
            if let connection = card.connection { tellNoDecision(connection) }
        }
        if message.blocking, result.added == nil { tellNoDecision(id) }
        if let finished = result.announceFinished { finishedQueue.append(finished) }
        refresh()
    }

    /// Connection `id` ended (a No or Esc in the terminal, the helper's own timeout, the process gone): its card goes.
    func handleClose(_ id: AgentConnectionID) {
        guard isRunning, !inbox.connectionClosed(id).isEmpty else { return }
        refresh()
    }

    /// Only a request that someone waits on, and the main agent's finished turn, can make a card: the session's name is read
    /// (from its session file) for those alone.
    private func mayMakeCard(_ event: AgentEvent, waiting: Bool) -> Bool {
        switch event.kind {
        case .permissionRequest, .question: waiting
        case .stopped(let backgroundTasksRunning): !backgroundTasksRunning && event.session.agentID == nil
        case .toolFinished, .promptSubmitted, .sessionEnded: false
        }
    }

    private func tellNoDecision(_ id: AgentConnectionID) {
        server.reply(AgentWireReply(decision: "none"), to: id)
    }

    // MARK: The person's answers

    /// Allow a permission request (never a question: Allow would let it run with no answer), and never one whose command is too
    /// long to be shown whole (`AgentCommandDisplay` cut it): the person must have been able to read what they allow. The views
    /// offer no Allow for such a card (`AgentCardOffer`); this holds the same rule for any other caller. Deny still works.
    func allow(_ cardID: String) {
        send(AgentWireReply(decision: "allow"), toCard: cardID) { $0.kind == .permission && !AgentCommandDisplay($0.detail).wasCut }
    }

    func deny(_ cardID: String) {
        send(AgentWireReply(decision: "deny", message: Self.denyMessage), toCard: cardID) { $0.kind == .permission }
    }

    /// Answers a one-part, pick-one question with one of its own options, character for character.
    func answer(_ cardID: String, option: String) {
        send(AgentWireReply(decision: "answer", answer: option), toCard: cardID) { card in
            card.kind == .question && card.answerable
                && card.options.contains { $0.unicodeScalars.elementsEqual(option.unicodeScalars) }
        }
    }

    /// The one way a decision leaves Island: to the card's own connection, once. The card goes whatever the server says, so
    /// a repeat finds nothing; a card that is gone, has no connection or does not `fit` gets nothing.
    private func send(_ reply: AgentWireReply, toCard cardID: String, if fits: (AgentCard) -> Bool) {
        guard let card = inbox.pending.first(where: { $0.id == cardID }), let connection = card.connection, fits(card) else { return }
        server.reply(reply, to: connection)
        _ = inbox.remove(cardID: cardID)
        refresh()
    }

    /// Brings the session's terminal or editor forward. The request still waits; only its banner goes.
    func openSession(_ cardID: String) {
        guard let card = inbox.pending.first(where: { $0.id == cardID }) ?? inbox.recent.first(where: { $0.id == cardID }),
              let bundleID = card.session.appBundleID else { return }
        _ = apps.bringToFront(bundleID: bundleID)
        if bannerShows(cardID) { dismissBanner() }
    }

    // MARK: The banner

    /// A click on the banner's close: it goes at once (a request stays in the tab, counted in the badge).
    func dismissBanner() {
        guard banner != nil else { return }
        takeDownBanner()
        presentNextBanner()
    }

    /// The pointer is over the banner: its countdown waits, and starts again in full when the pointer leaves.
    func holdBanner(_ hold: Bool) {
        guard banner != nil else { return }
        if hold {
            cancelCountdown?()
            cancelCountdown = nil
        } else {
            startCountdown()
        }
    }

    /// After any change to the inbox: the views' lists, the badge, and the banner.
    private func refresh() {
        pending = inbox.pending
        recent = inbox.recent
        model.setAgentPendingCount(pending.count)
        let waiting = Set(pending.map(\.id))
        shownCardIDs.formIntersection(waiting)
        if case .request(let id)? = banner, !waiting.contains(id) { takeDownBanner() }
        if banner == nil { presentNextBanner() } else { showBannerOnModel() }
    }

    /// Puts up the next banner when none is up: the oldest request that has not had one, else the oldest finished turn. A
    /// banner that is up is never replaced (a click aimed at it must not land on a newer request); the newer ones count in
    /// `more` and get their turn when it goes. While Mission Control is up it waits, as calendar alerts do; and it never covers a
    /// calendar alert that is showing: it waits for it to go the same way (the request stays in the tab meanwhile).
    private func presentNextBanner() {
        guard banner == nil, cancelRetry == nil else { return }
        let next: Banner
        if let card = inbox.pending.first(where: { !shownCardIDs.contains($0.id) }) {
            next = .request(cardID: card.id)
        } else if let finished = finishedQueue.first {
            next = .finished(finished)
        } else {
            retries = 0
            return
        }
        if retries < Self.maxRetries, isMissionControlActive() || isCalendarAlertShowing() {
            cancelRetry = schedule(now().addingTimeInterval(Self.retryInterval)) { [weak self] in
                guard let self else { return }
                cancelRetry = nil
                retries += 1
                presentNextBanner()
            }
            return
        }
        retries = 0
        switch next {
        case .request(let id): shownCardIDs.insert(id)
        case .finished: finishedQueue.removeFirst()
        }
        banner = next
        showBannerOnModel()
        startCountdown()
        // Only a request calls for the person: a finished turn is quiet.
        if case .request = next { playAttentionSound() }
    }

    /// The banner's card and how many other requests wait, on the model (only when they changed).
    private func showBannerOnModel() {
        let card: AgentCard
        let more: Int
        switch banner {
        case .request(let id)?:
            guard let shown = inbox.pending.first(where: { $0.id == id }) else { return }
            card = shown
            more = pending.count - 1
        case .finished(let finished)?:
            card = finished
            more = pending.count
        case nil:
            return
        }
        if model.agentBanner != card || model.agentMoreCount != more { model.showAgentBanner(card, more: more) }
    }

    private func startCountdown() {
        cancelCountdown?()
        cancelCountdown = nil
        let seconds: TimeInterval
        switch banner {
        case .request?: seconds = AgentLimits.bannerSeconds
        case .finished?: seconds = AgentLimits.finishedBannerSeconds
        case nil: return
        }
        cancelCountdown = schedule(now().addingTimeInterval(seconds)) { [weak self] in
            guard let self else { return }
            cancelCountdown = nil
            dismissBanner()
        }
    }

    private func takeDownBanner() {
        cancelCountdown?()
        cancelCountdown = nil
        guard banner != nil else { return }
        banner = nil
        model.dismissAgentBanner()
    }

    private func bannerShows(_ cardID: String) -> Bool {
        switch banner {
        case .request(let id)?: id == cardID
        case .finished(let card)?: card.id == cardID
        case nil: false
        }
    }

    // MARK: Expiry

    private func scheduleExpiry() {
        cancelExpiry = schedule(now().addingTimeInterval(Self.expiryInterval)) { [weak self] in
            guard let self, isRunning else { return }
            expireOldRequests()
            scheduleExpiry()
        }
    }

    /// A request lives ten minutes at most; its helper (if it still waits) is let go.
    private func expireOldRequests() {
        let expired = inbox.expire(at: now())
        guard !expired.isEmpty else { return }
        for card in expired {
            if let connection = card.connection { tellNoDecision(connection) }
        }
        refresh()
    }

    // MARK: Claude Code's settings

    /// Reads Claude Code's settings file again (it may have been edited by hand) and says how Island stands with it.
    func refreshConnection() {
        if let serverProblem {
            connection = .unavailable(serverProblem)
            return
        }
        guard let helperPath else {
            connection = .unavailable(Self.helperMissing)
            return
        }
        // A file that is not there is where everyone starts (not connected). A file that is there but cannot be read is a
        // problem the person should hear about: reading it as "not connected" would hide why Connect then fails.
        let existing: Data?
        do {
            existing = try Self.readSettings(at: settingsFile.resolvingSymlinksInPath())?.data
        } catch {
            let why: String
            if case AgentsConnectError.couldNotRead(let reason) = error { why = reason } else { why = error.localizedDescription }
            connection = .unavailable("Island could not read \(settingsFile.lastPathComponent): \(why)")
            return
        }
        if ClaudeSettingsEditor.isConnected(existing, helperPath: helperPath) {
            connection = .connected
        } else if ClaudeSettingsEditor.hasManagedEntries(existing) {
            connection = .needsRepair("Island's hooks in Claude Code's settings were written for another copy of Island. Connect again to repair them.")
        } else {
            connection = .notConnected
        }
    }

    /// What Connect will add, in words, for the tab to show before the person clicks.
    func preview() -> String {
        ClaudeSettingsEditor.preview(helperPath: helperPath ?? "(\(Self.helperMissing))", socketPath: socketPath)
    }

    /// Adds Island's hooks to Claude Code's settings. Only ever called from the person's click.
    func connect() throws {
        // With no socket nothing could answer, and the hooks would only make every request fall back: the tab disables the
        // button, and this is the safety net for any other caller.
        if let serverProblem { throw AgentsConnectError.agentsOff(serverProblem) }
        guard let helperPath else { throw AgentsConnectError.helperMissing }
        let socketPath = socketPath
        try rewriteSettings { existing in try ClaudeSettingsEditor.connect(into: existing, helperPath: helperPath, socketPath: socketPath) }
    }

    /// Takes Island's hooks out again, and nothing else. With no settings file there is nothing to do.
    func disconnect() throws {
        try rewriteSettings { existing in try existing.map { try ClaudeSettingsEditor.disconnect(from: $0) } }
    }

    /// Reads the settings file (through a link, to the file it points at), lets `change` work out the new bytes, backs the
    /// file up and writes them in one step, keeping its permissions (a new file is private). A file `change` refuses, a nil
    /// result or the same bytes leave everything exactly as it was, without even a backup.
    private func rewriteSettings(_ change: (Data?) throws -> Data?) throws {
        defer { refreshConnection() }
        let file = settingsFile.resolvingSymlinksInPath()
        let existing = try Self.readSettings(at: file)
        let updated: Data?
        do {
            updated = try change(existing?.data)
        } catch let error as ClaudeSettingsError {
            throw AgentsConnectError(error)
        }
        guard let updated, updated != existing?.data else { return }
        // A link that is still a link after resolving points at nothing: writing here would replace it with a plain file.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil { throw AgentsConnectError.brokenLink }
        do {
            _ = try ClaudeSettingsLocation.backup(file)
        } catch {
            throw AgentsConnectError.couldNotBackUp(error.localizedDescription)
        }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw AgentsConnectError.couldNotWrite(error.localizedDescription)
        }
        try Self.writePrivately(updated, to: file, mode: mode_t(existing?.mode ?? 0o600), onTempCreated: onSettingsTempCreated ?? { _ in })
    }

    /// Replaces the file at `url` with `data` in one step, giving it exactly `mode`, and never lets anyone else read the new
    /// content on the way. `Data.write(options: .atomic)` would not do: its temp file gets the umask's mode (0644) and holds
    /// the whole new file, secrets under `env` included, for as long as it is written.
    ///
    /// The temp file sits in the same folder (so `rename` is one step), has a name nobody can guess, and is made with
    /// `O_EXCL` and mode 0600 from its first moment (the umask can only take bits away). It is written in full, synced, given
    /// `mode`, and renamed over `url`. On any failure it is removed and the file at `url` is exactly as it was.
    /// `onTempCreated` sees the temp file the moment it exists, before a byte is written (for tests).
    nonisolated static func writePrivately(_ data: Data, to url: URL, mode: mode_t, onTempCreated: (URL) -> Void = { _ in }) throws {
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).island-tmp-\(UUID().uuidString)", isDirectory: false)
        let fd = temp.withUnsafeFileSystemRepresentation { open($0!, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600) }
        guard fd >= 0 else { throw AgentsConnectError.couldNotWrite(String(cString: strerror(errno))) }
        onTempCreated(temp)

        var failure: Int32 = 0
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    failure = errno
                    return
                }
                offset += written
            }
        }
        if failure == 0, fsync(fd) != 0 { failure = errno }
        if failure == 0, fchmod(fd, mode) != 0 { failure = errno }
        if close(fd) != 0, failure == 0 { failure = errno }
        if failure == 0 {
            let renamed = temp.withUnsafeFileSystemRepresentation { from in
                url.withUnsafeFileSystemRepresentation { to in rename(from!, to!) }
            }
            if renamed != 0 { failure = errno }
        }
        guard failure != 0 else { return }
        temp.withUnsafeFileSystemRepresentation { _ = unlink($0!) }
        throw AgentsConnectError.couldNotWrite(String(cString: strerror(failure)))
    }

    /// The file's bytes and permission bits, or nil when there is no file.
    private static func readSettings(at file: URL) throws -> (data: Data, mode: Int)? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw AgentsConnectError.couldNotRead(error.localizedDescription)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let mode = (attributes?[.posixPermissions] as? Int).map { $0 & 0o7777 } ?? 0o600
        return (data, mode)
    }

    /// Why the server could not start, as a person reads it.
    static func reason(_ error: Error) -> String {
        guard let error = error as? AgentSocketServer.StartError else { return error.localizedDescription }
        switch error {
        case .pathTooLong:
            return "the path of Island's data folder is too long for its socket."
        case .unsafeFolder:
            return "the folder for Island's socket can be used by others, or is not a plain folder, so Island leaves it alone."
        case .notASocket:
            return "something that is not a socket is in the way where Island's socket goes."
        case .addressInUse:
            return "another copy of Island is already listening on its socket."
        case .system(let call, let code):
            return "the system refused to open Island's socket (\(call): \(String(cString: strerror(code))))."
        }
    }
}
