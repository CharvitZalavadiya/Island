import Foundation

/// Which connection between the helper and Island carried a request. Island makes the number; it never travels on the wire.
public typealias AgentConnectionID = UInt64

/// The numbers the Agents feature stands on (the design's constraints, in one place).
public enum AgentLimits {
    /// An agent banner stays this long (it holds while the pointer is on it). Calendar alerts keep their own 10.
    public static let bannerSeconds: TimeInterval = 30
    /// The "finished" banner.
    public static let finishedBannerSeconds: TimeInterval = 10
    /// A waiting request (a question too) lives this long, then the terminal prompt is the only place left to answer.
    public static let requestLifetime: TimeInterval = 600
    /// A turn shorter than this does not announce that it finished.
    public static let minimumTurnSeconds: TimeInterval = 20
    /// The `timeout` Connect writes on the blocking hook, in seconds (Claude Code reads it in seconds).
    public static let hookTimeoutSeconds = 600
    /// The longest hook payload or wire line Island will look at. Anything longer is ignored, never answered.
    public static let maxMessageBytes = 1_048_576
    /// The most of a command a card shows, in Unicode scalars. A longer command is cut there, and cannot be allowed from Island
    /// (only denied, or decided in the terminal): the person must be able to read what they approve.
    public static let commandDisplayLimit = 4_000
}

/// The session an event belongs to, as much of it as the hook says.
public struct AgentSessionInfo: Equatable, Sendable {
    public var sessionID: String
    public var cwd: String
    /// The session file, where the name is read from.
    public var transcriptPath: String?
    /// Set when a subagent caused the event: its `session_id` is the parent's.
    public var agentID: String?
    /// The terminal or editor the session runs in, as the helper found it; nil when none was found (tmux, ssh).
    public var appBundleID: String?

    public init(sessionID: String, cwd: String, transcriptPath: String? = nil, agentID: String? = nil, appBundleID: String? = nil) {
        self.sessionID = sessionID
        self.cwd = cwd
        self.transcriptPath = transcriptPath
        self.agentID = agentID
        self.appBundleID = appBundleID
    }
}

/// What happened, in words that do not depend on which agent said it.
public enum AgentEventKind: Equatable, Sendable {
    /// A tool wants to run and the person must say yes or no. `inputKey` is the canonical, sorted-keys JSON of `tool_input`:
    /// it matches a `PostToolUse` to its card, because `PermissionRequest` has no `tool_use_id`.
    case permissionRequest(tool: String, detail: String, toolUseID: String?, inputKey: String)
    /// A multiple-choice question. `answerable` is true for one pick-one question: its options become buttons.
    case question(text: String, options: [String], answerable: Bool)
    /// A tool ran, whether it succeeded or failed. Clears the card of the request that preceded it.
    case toolFinished(toolUseID: String?, tool: String?, inputKey: String?)
    case promptSubmitted
    /// A turn ended. With background work still running it is only paused, not finished.
    case stopped(backgroundTasksRunning: Bool)
    case sessionEnded
}

public struct AgentEvent: Equatable, Sendable {
    public var session: AgentSessionInfo
    public var kind: AgentEventKind

    public init(session: AgentSessionInfo, kind: AgentEventKind) {
        self.session = session
        self.kind = kind
    }
}

/// What the person decided. `noDecision` hands the request back to the agent's own terminal prompt.
public enum AgentDecision: Equatable, Sendable {
    case allow
    case deny(message: String?)
    case answer(label: String)
    case noDecision
}

public enum AgentCardKind: Equatable, Sendable {
    case permission, question, finished
}

/// One thing the person can see in the banner and the Agents tab.
public struct AgentCard: Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: AgentCardKind
    public var session: AgentSessionInfo
    /// The session's name (custom title, else automatic title, else the folder's name).
    public var label: String
    public var title: String
    public var detail: String
    /// The answers a question offers.
    public var options: [String]
    public var answerable: Bool
    public var toolUseID: String?
    public var inputKey: String?
    /// The connection whose request this is; an answer is written to it and to nothing else. Nil when nothing waits.
    public var connection: AgentConnectionID?
    public var createdAt: Date

    public init(id: String, kind: AgentCardKind, session: AgentSessionInfo, label: String, title: String, detail: String,
                options: [String] = [], answerable: Bool = false, toolUseID: String? = nil, inputKey: String? = nil,
                connection: AgentConnectionID? = nil, createdAt: Date) {
        self.id = id
        self.kind = kind
        self.session = session
        self.label = label
        self.title = title
        self.detail = detail
        self.options = options
        self.answerable = answerable
        self.toolUseID = toolUseID
        self.inputKey = inputKey
        self.connection = connection
        self.createdAt = createdAt
    }
}
