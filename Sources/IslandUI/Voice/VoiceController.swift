import Darwin
import Foundation
import Observation
import IslandCore

/// The voice assistant's session: listening, the check step, then the quick lane (open an app or a page) or Claude in iTerm,
/// and the result, all shown in the island's voice banner (`IslandModel.voice`).
///
/// THE STATES. idle (no banner) → listening → confirming (the check step, counting down) → working → done or failed, which
/// clear themselves after `resultSeconds`. Every change of what the banner shows goes through `setCard`. A notice
/// (`showNotice`, such as "Input Monitoring is not allowed") is a failed card with no steps outside any session.
///
/// THE MICROPHONE IS ON ONLY WHILE THE BANNER SAYS LISTENING. Every way out of listening (a second double-tap, the listener's
/// silence or the controller's own 1.5 s timer, the 60 s cap, a listener failure, Cancel, quit) goes through `cleanup()`,
/// which stops the listener and cancels every timer. `cleanup()` runs on every change of state, so no way out can forget it.
///
/// NOTHING RUNS BEFORE THE CHECK STEP ENDS. The command is routed and run only from `send()`, which only works while
/// confirming: the person pressed Send, or the countdown reached zero.
///
/// THE SPOKEN WORDS ARE UNTRUSTED. They are only shown (`VoiceCard.transcript`, cut to `transcriptDisplayLimit` characters)
/// and handed to `ClaudeLaunchPlan`, which puts them in a private file; they are never put into a shell or AppleScript string
/// here. That file is removed by the shell line that reads it, or by this controller when the line never ran (iTerm failed,
/// the prompt was not taken in time, the person cancelled or Island quit), so the words are not left on disk.
///
/// A STEP IS DONE ONLY AFTER IT REALLY SUCCEEDED. "Opening iTerm" is done when iTerm says its window is there, "Starting
/// Claude" and "Prompt sent" when the shell line has taken the prompt file. A failure names the step and nothing after it runs.
///
/// STALE WORK IS DROPPED. `generation` goes up in every `cleanup()`. Timers, listener callbacks and the iTerm launch carry the
/// generation they began in and do nothing once it moved on, so a recognizer's late word, or an iTerm call that comes back
/// after Cancel, cannot touch a later session or bring a banner back.
@Observable
@MainActor
final class VoiceController {
    typealias Schedule = (_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void

    /// Quiet this long after the newest word ends listening (the listener also says so; whichever comes first).
    static let silenceSeconds: TimeInterval = 1.5
    /// Listening stops this long after it started, whatever is going on.
    static let listeningCap: TimeInterval = 60
    /// The check step's countdown, in whole seconds, one tick a second.
    static let countdownSeconds = 3
    /// How long a done or failed banner stays.
    static let resultSeconds: TimeInterval = 6
    /// How long a notice (`showNotice`) stays: longer than a result, as it tells the person what to do.
    static let noticeSeconds: TimeInterval = 10
    /// How long iTerm's shell has to take the prompt file before the launch counts as failed.
    static let consumeTimeout: TimeInterval = 10
    /// The most characters of the transcript the banner is given (Claude still gets every word).
    static let transcriptDisplayLimit = 4_000
    static let connectHint = "Connect Claude Code in the Agents tab to see its approvals here."
    /// When iTerm's shell did not take the prompt in time (`claude` not found there, most likely). Fits the banner's two lines.
    static let notStartedMessage =
        "Claude did not start in iTerm within \(Int(consumeTimeout)) s. Is claude on its shell's PATH? Nothing was sent; Island removed the prompt."

    /// What the banner shows; nil when it shows nothing.
    private(set) var card: VoiceCard?

    /// A session is under way: listening, checking or running. A done or failed banner is not busy (a double-tap starts anew).
    var isBusy: Bool {
        switch card?.phase {
        case .listening?, .confirming?, .working?: true
        case .done?, .failed?, nil: false
        }
    }

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let listener: SpeechListening
    @ObservationIgnored private let opener: AppOpening
    @ObservationIgnored private let iterm: ITermLaunching
    @ObservationIgnored private let promptDirectory: URL
    @ObservationIgnored private let agentsConnected: () -> Bool
    @ObservationIgnored private let schedule: Schedule

    @ObservationIgnored private var generation = 0
    /// Everything heard in this session, whole: what is routed and what Claude gets.
    @ObservationIgnored private var heard = ""
    @ObservationIgnored private var cancelSilence: (() -> Void)?
    @ObservationIgnored private var cancelCap: (() -> Void)?
    @ObservationIgnored private var cancelTick: (() -> Void)?
    @ObservationIgnored private var cancelDismiss: (() -> Void)?
    /// The prompt file of the launch under way, until the session ends.
    @ObservationIgnored private var promptFile: URL?
    /// The latest Claude-lane launch. It is cancelled, not forgotten, on cleanup, so tests can wait for it to come back.
    @ObservationIgnored private(set) var launchTask: Task<Void, Never>?
    /// The "Connect Claude Code" note is shown once per launch of Island.
    @ObservationIgnored private var connectHintShown = false
    @ObservationIgnored private var isShutDown = false

    /// `promptDirectory` is where prompt files are written (`ClaudeLaunchPlan` keeps it private). `agentsConnected` says whether
    /// Claude Code is connected to Island's Agents tab. `schedule(delay, action)` runs `action` after `delay` seconds and returns
    /// a closure that cancels it. Nothing here touches the Mac until the first double-tap.
    init(model: IslandModel, listener: SpeechListening, opener: AppOpening, iterm: ITermLaunching, promptDirectory: URL,
         agentsConnected: @escaping () -> Bool,
         schedule: @escaping Schedule = { delay, action in VoiceController.systemSchedule(delay, action) }) {
        self.model = model
        self.listener = listener
        self.opener = opener
        self.iterm = iterm
        self.promptDirectory = promptDirectory
        self.agentsConnected = agentsConnected
        self.schedule = schedule
    }

    // MARK: What the person does

    /// Starts listening when nothing is under way (and voice is on in Settings); while listening, stops and shows the check
    /// step. While checking or working it does nothing: one session at a time.
    func doubleTapped() {
        switch card?.phase {
        case .listening?:
            finishListening()
        case .confirming?, .working?:
            return
        case .done?, .failed?, nil:
            guard !isShutDown, model.settings.settings.voiceEnabled else { return }
            startListening()
        }
    }

    /// Runs the command now. Only during the check step: anything else is ignored.
    func send() {
        guard card?.phase == .confirming else { return }
        cleanup()
        run(VoiceCommandRouter.route(heard))
    }

    /// Stops everything and clears the banner. From listening or checking nothing has run. While iTerm is being opened the launch
    /// is dropped: its prompt file is removed at once, so if the typed line still runs, `claude` starts without the words.
    func cancel() {
        cleanup()
        clearCard()
    }

    /// Island is quitting: the microphone goes off, the banner goes, and nothing starts again.
    func shutdown() {
        isShutDown = true
        cleanup()
        clearCard()
    }

    /// Shows `message` on a banner of its own, for something the person must do outside a session (allow Input Monitoring, for
    /// example). It looks like a failure before any step (a red cross beside the words), because that is what it is: a permission
    /// missing. It is NOT a session: it is never shown over one (while listening, checking or working it is dropped, so it can
    /// neither cancel nor leak one), it does not count as busy (a double-tap while it shows starts listening), and it goes by
    /// itself after `noticeSeconds`. Its card is marked `isNotice`, so the island treats it as information only: it does not take
    /// the pointer or hold a calendar alert, and a click on it calls `dismissNotice`.
    func showNotice(_ message: String) {
        guard !isShutDown, !isBusy else { return }
        cleanup()
        heard = ""
        setCard(.failed, message: message, isNotice: true)
        scheduleDismiss(after: Self.noticeSeconds)
    }

    /// Takes away the notice with `message` (what it asked for has happened, for example Input Monitoring was allowed), but only
    /// while that notice is the card showing: a session's card, a failed command's card or another notice is left as it is. Only
    /// the notice's own dismiss timer is cancelled; no `cleanup()`, so the generation, the microphone and any timer of a session
    /// are not touched (none can be running while a notice shows: starting one replaces the notice).
    func dismissNotice(_ message: String) {
        // Only `showNotice` makes a card marked as a notice; every other card (`setCard`) is not one.
        guard let card, card.isNotice, card.message == message else { return }
        cancelDismiss?()
        cancelDismiss = nil
        clearCard()
    }

    // MARK: Listening

    private func startListening() {
        cleanup()
        heard = ""
        setCard(.listening)
        let current = generation
        cancelCap = schedule(Self.listeningCap) { [weak self] in
            guard let self, generation == current else { return }
            finishListening()
        }
        // Last: a listener may report a failure from inside `start`, and that has to be the final word.
        listener.start { [weak self] event in
            guard let self, generation == current, card?.phase == .listening else { return }
            handle(event)
        }
    }

    private func handle(_ event: SpeechEvent) {
        switch event {
        case .partial(let text):
            guard !Self.isBlank(text) else { return }
            heard = text
            setCard(.listening)
            restartSilenceTimer()
        case .final(let text):
            if !Self.isBlank(text) { heard = text }
            finishListening()
        case .silence:
            // Before the first word the person may still be about to speak; the cap ends it if they never do.
            if !Self.isBlank(heard) { finishListening() }
        case .failed(let failure):
            fail(failure)
        }
    }

    private func restartSilenceTimer() {
        cancelSilence?()
        let current = generation
        cancelSilence = schedule(Self.silenceSeconds) { [weak self] in
            guard let self, generation == current else { return }
            finishListening()
        }
    }

    /// The microphone goes off; with words, the check step starts, without them it says nothing was heard.
    private func finishListening() {
        cleanup()
        guard !Self.isBlank(heard) else { return fail(.nothingHeard) }
        countDown(from: Self.countdownSeconds)
    }

    private func countDown(from seconds: Int) {
        setCard(.confirming, secondsLeft: seconds)
        let current = generation
        cancelTick = schedule(1) { [weak self] in
            guard let self, generation == current else { return }
            if seconds > 1 { countDown(from: seconds - 1) } else { send() }
        }
    }

    // MARK: Running the command

    private enum StepID: String {
        case heard, iterm, claude, prompt

        var title: String {
            switch self {
            case .heard: "Heard it"
            case .iterm: "Opening iTerm"
            case .claude: "Starting Claude"
            case .prompt: "Prompt sent"
            }
        }
    }

    private static func step(_ id: StepID, _ state: VoiceStep.State) -> VoiceStep {
        VoiceStep(id: id.rawValue, title: id.title, state: state)
    }

    private static let heardStep = step(.heard, .done)

    private func run(_ command: VoiceCommand) {
        switch command {
        case .open(let name, let site): open(name: name, site: site)
        case .search(let site, let query, let url):
            let browser = browserName
            openPage(url, doing: "Searching \(site) in \(browser)", done: "Searched \(site) for \(query) in \(browser)",
                     failed: "Could not open the \(site) search in \(browser).")
        case .askClaude(let text): askClaude(text)
        }
    }

    private var browserName: String { opener.defaultBrowserName ?? "your browser" }

    /// An installed app first, then the site for that name; with neither, the request goes to Claude.
    private func open(name: String, site: URL?) {
        let doing = "Opening \(name)"
        setCard(.working, steps: [Self.heardStep, VoiceStep(id: "open", title: doing, state: .running)])
        if opener.openApp(named: name) {
            return finish(steps: [Self.heardStep, VoiceStep(id: "open", title: doing, state: .done)], message: "Opened \(name)")
        }
        guard let site else {
            // Not an app and no known site ("start the music", "open iterm with claude"): Claude gets the words as spoken,
            // never "app not found".
            return askClaude(heard.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let place = "\(Self.shortHost(site)) in \(browserName)"
        openPage(site, doing: "Opening \(place)", done: "Opened \(place)", failed: "Could not open \(place).")
    }

    private func openPage(_ url: URL, doing: String, done: String, failed: String) {
        func line(_ state: VoiceStep.State) -> VoiceStep { VoiceStep(id: "open", title: doing, state: state) }
        setCard(.working, steps: [Self.heardStep, line(.running)])
        guard opener.openURL(url) else { return fail(.failed(failed), steps: [Self.heardStep, line(.failed)]) }
        finish(steps: [Self.heardStep, line(.done)], message: done)
    }

    /// "www.youtube.com" as "youtube.com".
    private static func shortHost(_ url: URL) -> String {
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Checks what can be checked before anything runs (the folder, iTerm), writes the prompt file, then opens iTerm.
    private func askClaude(_ prompt: String) {
        let path = model.settings.settings.voiceFolder
        guard !path.isEmpty else { return fail(.noFolder, steps: [Self.heardStep]) }
        // The line's `cd` would stop `claude` from starting, after the prompt was taken: that would look sent and not be.
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            return fail(.failed("The folder for new Claude sessions is not there any more (\(path)). Choose one in Settings, then try again."),
                        steps: [Self.heardStep])
        }
        guard iterm.isInstalled else { return fail(.itermMissing, steps: [Self.heardStep, Self.step(.iterm, .failed)]) }
        let plan: ClaudeLaunchPlan
        do {
            plan = try ClaudeLaunchPlan.make(prompt: prompt, folder: URL(fileURLWithPath: path, isDirectory: true),
                                             promptDirectory: promptDirectory)
        } catch {
            return fail(.failed(Self.planFailure(error)), steps: [Self.heardStep])
        }
        promptFile = plan.promptFile
        setCard(.working, steps: [Self.heardStep, Self.step(.iterm, .running)])
        let current = generation
        launchTask = Task { [weak self] in await self?.launch(plan, generation: current) }
    }

    private func launch(_ plan: ClaudeLaunchPlan, generation current: Int) async {
        // A Cancel can come before this task's first turn (Return then Esc handled back to back): then iTerm is never asked.
        guard generation == current else { return Self.remove(plan.promptFile) }
        do {
            try await iterm.run(command: plan.shellCommand)
        } catch {
            guard generation == current else { return Self.remove(plan.promptFile) }
            return fail(Self.launchFailure(error), steps: [Self.heardStep, Self.step(.iterm, .failed)])
        }
        guard generation == current else { return Self.remove(plan.promptFile) }
        setCard(.working, steps: [Self.heardStep, Self.step(.iterm, .done), Self.step(.claude, .running)])

        let consumed = await iterm.waitUntilConsumed(file: plan.promptFile, timeout: Self.consumeTimeout)
        guard generation == current else { return Self.remove(plan.promptFile) }
        guard consumed else {
            // The line takes the file only when it finds `claude` and enters the folder (`ClaudeLaunchPlan`), so this is also
            // what a `claude` missing from iTerm's shell looks like. `fail` removes the file; if the typed line runs later, it
            // finds no prompt and `claude` gets no words.
            return fail(.failed(Self.notStartedMessage),
                        steps: [Self.heardStep, Self.step(.iterm, .done), Self.step(.claude, .failed)])
        }
        var message = "Sent to Claude in iTerm"
        if !connectHintShown, !agentsConnected() {
            connectHintShown = true
            message += ". " + Self.connectHint
        }
        finish(steps: [Self.heardStep, Self.step(.iterm, .done), Self.step(.claude, .done), Self.step(.prompt, .done)],
               message: message)
    }

    private static func launchFailure(_ error: Error) -> VoiceFailure {
        switch error as? VoiceFailure {
        case .failed(let why)?: .failed("iTerm could not be opened: \(why)")
        case let failure?: failure
        case nil: .failed("iTerm could not be opened: \(error.localizedDescription)")
        }
    }

    private static func planFailure(_ error: Error) -> String {
        let why: String
        switch error as? ClaudeLaunchPlanError {
        case .unsafeCharacter?: why = "a path has a line break or another control character in it"
        case .unsafePromptDirectory?: why = "its prompt folder is a link or belongs to someone else"
        case .cannotWritePromptFile(let code)?: why = "the prompt file could not be written (\(String(cString: strerror(code))))"
        case .invalidFileName?, .emptyClaudeCommand?: why = "the command could not be built"
        case nil: why = error.localizedDescription
        }
        return "Island could not prepare the prompt for Claude: \(why). Nothing was run."
    }

    // MARK: Ending

    private func finish(steps: [VoiceStep], message: String) {
        cleanup()
        setCard(.done, steps: steps, message: message)
        scheduleDismiss(after: Self.resultSeconds)
    }

    private func fail(_ failure: VoiceFailure, steps: [VoiceStep] = []) {
        cleanup()
        setCard(.failed, steps: steps, message: failure.message)
        scheduleDismiss(after: Self.resultSeconds)
    }

    private func scheduleDismiss(after delay: TimeInterval) {
        let current = generation
        cancelDismiss = schedule(delay) { [weak self] in
            guard let self, generation == current else { return }
            cleanup()
            clearCard()
        }
    }

    /// Runs on every change of state: the microphone goes off, every timer is cancelled, a launch under way is dropped and its
    /// prompt file removed (a file the shell already took is gone, and removing it again does nothing).
    private func cleanup() {
        generation += 1
        listener.stop()
        cancelSilence?()
        cancelCap?()
        cancelTick?()
        cancelDismiss?()
        cancelSilence = nil
        cancelCap = nil
        cancelTick = nil
        cancelDismiss = nil
        launchTask?.cancel()
        if let promptFile {
            Self.remove(promptFile)
            self.promptFile = nil
        }
    }

    // MARK: The banner

    private func setCard(_ phase: VoicePhase, steps: [VoiceStep] = [], secondsLeft: Int? = nil, message: String? = nil,
                         isNotice: Bool = false) {
        let shown = VoiceCard(phase: phase, transcript: String(heard.prefix(Self.transcriptDisplayLimit)), steps: steps,
                              secondsLeft: secondsLeft, message: message, isNotice: isNotice)
        card = shown
        model.showVoice(shown)
    }

    private func clearCard() {
        heard = ""
        card = nil
        model.dismissVoice()
    }

    // MARK: Helpers

    private static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    /// `unlink`, not `removeItem`: it never follows a link or empties a folder that might have taken the file's place.
    private static func remove(_ file: URL) {
        _ = unlink(file.path)
    }

    /// The app's timers: `action` on the main run loop after `delay` seconds (also while a menu is tracking).
    nonisolated static func systemSchedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return { timer.invalidate() }
    }
}
