import Foundation

/// What one event did to the inbox, for the controller to act on (show a banner, answer a connection "no decision", ...).
public struct AgentInboxResult: Equatable, Sendable {
    /// The card the event made.
    public var added: AgentCard?
    /// The pending cards the event took away. Any that still hold a connection must be told "no decision".
    public var cleared: [AgentCard]
    /// A finished turn worth a banner: long enough, and the person is not already in that session's app.
    public var announceFinished: AgentCard?

    public init(added: AgentCard? = nil, cleared: [AgentCard] = [], announceFinished: AgentCard? = nil) {
        self.added = added
        self.cleared = cleared
        self.announceFinished = announceFinished
    }
}

/// What is waiting on the person, and the turns that finished lately. A plain value: no clock, no IO; the caller passes `now`.
///
/// The controller feeds it every event and every connection that closes. The whole point is that a card goes away when the
/// request was answered somewhere else, and not before, so the rules are narrow:
/// - A card goes when its own connection closes, when it expires, or when the person answers it (`remove`).
/// - A finished tool clears the OLDEST card it matches, in the same session. A permission card matches by `toolUseID` when
///   both sides have one, else by tool and input. A question card matches the `AskUserQuestion` tool finishing.
/// - The main agent's `Stop` and `UserPromptSubmit` clear that session's cards that no subagent made; its `SessionEnd`
///   clears them all. A subagent's own `Stop`, prompt or end clears nothing and never starts or ends a turn.
/// - No event ever touches another session's cards.
public struct AgentInbox: Sendable {
    /// The most finished turns kept.
    public static let recentLimit = 20
    private static let questionTool = "AskUserQuestion"

    /// Waiting requests, oldest first.
    public private(set) var pending: [AgentCard] = []
    /// Finished turns, newest first, at most `recentLimit`. They wait for nobody, so they are never in `pending`.
    public private(set) var recent: [AgentCard] = []

    /// A card has no field for its tool, and a finished tool is matched by name, so the inbox keeps it (card id to tool).
    private var tools: [String: String] = [:]
    /// When each session's current turn began: its main agent's last prompt.
    private var turnStarts: [String: Date] = [:]

    public init() {}

    // MARK: Events

    /// Takes one event in. `connection` is the connection that carries a request; a request nobody waits on (`nil`) makes
    /// no card. `frontmostBundleID` is the app the person is looking at now.
    public mutating func apply(_ event: AgentEvent, label: String, connection: AgentConnectionID?, frontmostBundleID: String?, at now: Date) -> AgentInboxResult {
        let session = event.session
        let sessionID = session.sessionID
        let isMainAgent = session.agentID == nil

        switch event.kind {
        case .permissionRequest(let tool, let detail, let toolUseID, let inputKey):
            guard let connection else { return AgentInboxResult() }
            let card = AgentCard(id: Self.newID(connection), kind: .permission, session: session, label: label,
                                 title: "wants to use \(tool)", detail: detail, toolUseID: toolUseID, inputKey: inputKey,
                                 connection: connection, createdAt: now)
            tools[card.id] = tool
            pending.append(card)
            return AgentInboxResult(added: card)

        case .question(let text, let options, let answerable):
            guard let connection else { return AgentInboxResult() }
            let card = AgentCard(id: Self.newID(connection), kind: .question, session: session, label: label,
                                 title: "asks a question", detail: text, options: options, answerable: answerable,
                                 connection: connection, createdAt: now)
            pending.append(card)
            return AgentInboxResult(added: card)

        case .toolFinished(let toolUseID, let tool, let inputKey):
            // A finished tool from any agent counts: the cards of one session are shared by its main agent and subagents.
            guard let index = pending.firstIndex(where: { Self.card($0, isClearedBy: sessionID, toolUseID: toolUseID, tool: tool, inputKey: inputKey, tools: tools) }) else {
                return AgentInboxResult()
            }
            return AgentInboxResult(cleared: [take(at: index)])

        case .promptSubmitted:
            guard isMainAgent else { return AgentInboxResult() }
            turnStarts[sessionID] = now
            return AgentInboxResult(cleared: removeMainAgentCards(of: sessionID))

        case .stopped(let backgroundTasksRunning):
            guard isMainAgent else { return AgentInboxResult() }
            var result = AgentInboxResult(cleared: removeMainAgentCards(of: sessionID))
            // With background work still running the turn is only paused: not finished, and its start is kept so the real
            // end is timed from the prompt.
            guard !backgroundTasksRunning, let start = turnStarts.removeValue(forKey: sessionID) else { return result }
            guard now.timeIntervalSince(start) >= AgentLimits.minimumTurnSeconds else { return result }

            let card = AgentCard(id: Self.newID(nil), kind: .finished, session: session, label: label, title: "finished",
                                 detail: "", createdAt: now)
            recent.insert(card, at: 0)
            if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
            // An app nobody knows (tmux, ssh) is never "the one in front", so its finish is announced.
            let appIsFront = frontmostBundleID != nil && frontmostBundleID == session.appBundleID
            if !appIsFront { result.announceFinished = card }
            return result

        case .sessionEnded:
            guard isMainAgent else { return AgentInboxResult() }
            turnStarts[sessionID] = nil
            return AgentInboxResult(cleared: removeCards { $0.session.sessionID == sessionID })
        }
    }

    // MARK: Other ways a card goes

    /// The connection `id` closed: whoever was waiting on it is gone, so its cards are too.
    public mutating func connectionClosed(_ id: AgentConnectionID) -> [AgentCard] {
        removeCards { $0.connection == id }
    }

    /// The person answered it (or it was dismissed); nil when no such card is pending.
    public mutating func remove(cardID: String) -> AgentCard? {
        guard let index = pending.firstIndex(where: { $0.id == cardID }) else { return nil }
        return take(at: index)
    }

    /// Takes away every card that has waited `AgentLimits.requestLifetime` or more, a question as much as a permission.
    public mutating func expire(at now: Date) -> [AgentCard] {
        removeCards { now.timeIntervalSince($0.createdAt) >= AgentLimits.requestLifetime }
    }

    // MARK: Private

    private static func newID(_ connection: AgentConnectionID?) -> String {
        "\(connection ?? 0)-\(UUID().uuidString)"
    }

    /// Whether a finished tool takes this card away.
    private static func card(_ card: AgentCard, isClearedBy sessionID: String, toolUseID: String?, tool: String?, inputKey: String?, tools: [String: String]) -> Bool {
        guard card.session.sessionID == sessionID else { return false }
        switch card.kind {
        case .permission:
            // Two different ids are two different calls, whatever their tool and input say.
            if let cardID = card.toolUseID, let finishedID = toolUseID { return cardID == finishedID }
            guard let tool, let inputKey, let cardKey = card.inputKey else { return false }
            return tools[card.id] == tool && cardKey == inputKey
        case .question:
            return tool == questionTool
        case .finished:
            return false
        }
    }

    private mutating func take(at index: Int) -> AgentCard {
        let card = pending.remove(at: index)
        tools[card.id] = nil
        return card
    }

    private mutating func removeCards(where shouldRemove: (AgentCard) -> Bool) -> [AgentCard] {
        var kept: [AgentCard] = []
        var removed: [AgentCard] = []
        for card in pending {
            if shouldRemove(card) { removed.append(card) } else { kept.append(card) }
        }
        guard !removed.isEmpty else { return [] }
        pending = kept
        for card in removed { tools[card.id] = nil }
        return removed
    }

    /// The cards of one session that its main agent owns: a subagent's (it has an `agentID`) outlive the main agent's turn.
    private mutating func removeMainAgentCards(of sessionID: String) -> [AgentCard] {
        removeCards { $0.session.sessionID == sessionID && $0.session.agentID == nil }
    }
}
