import Foundation

/// Where a spoken command is, as the voice banner shows it. The banner is drawn from this alone; `VoiceController` moves it on.
public enum VoicePhase: Equatable, Sendable {
    /// The microphone is on and the person is speaking.
    case listening
    /// The words were understood; the check step counts down before anything runs, and the person can send, edit or cancel.
    case confirming
    /// The steps (open iTerm, start Claude, send the prompt) are running.
    case working
    /// Every step really succeeded.
    case done
    /// A step failed; `VoiceCard.message` names it and nothing after it ran.
    case failed
}

/// One line in the banner's list of steps. It is shown done only after the step really succeeded.
public struct VoiceStep: Equatable, Identifiable, Sendable {
    public enum State: Equatable, Sendable { case running, done, failed }

    /// A stable key (for example "heard", "iterm", "claude", "prompt"), so a line keeps its identity as its state changes.
    public var id: String
    /// What the line says, for example "Opening iTerm".
    public var title: String
    public var state: State

    public init(id: String, title: String, state: State) {
        self.id = id
        self.title = title
        self.state = state
    }
}

/// Everything the voice banner shows at one moment. Pure data, so the banner, its size and its pointer rules can be tested
/// without a window, a microphone or iTerm.
public struct VoiceCard: Equatable, Sendable {
    public var phase: VoicePhase
    /// What was heard so far (the final text while confirming). Spoken text is untrusted: it is only ever displayed.
    public var transcript: String
    public var steps: [VoiceStep]
    /// The check step's countdown, in whole seconds; nil outside it.
    public var secondsLeft: Int?
    /// The failure or result line, if there is one.
    public var message: String?
    /// A notice outside any session (for example "Input Monitoring is not allowed"): drawn like a failure, but only information.
    /// It does not take the pointer, a calendar alert or an agent's banner shows over it, and a click puts it away.
    public var isNotice: Bool

    public init(phase: VoicePhase, transcript: String, steps: [VoiceStep], secondsLeft: Int?, message: String?, isNotice: Bool = false) {
        self.phase = phase
        self.transcript = transcript
        self.steps = steps
        self.secondsLeft = secondsLeft
        self.message = message
        self.isNotice = isNotice
    }
}
