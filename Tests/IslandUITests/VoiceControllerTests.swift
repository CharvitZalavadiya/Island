import Darwin
import Foundation
import Testing
import IslandCore
@testable import IslandUI

// The voice controller, tried with no microphone, no apps, no iTerm and no real timer: a fake listener lets the test speak,
// fake ports record what would have been opened or typed, and a manual clock fires the timers. The prompt folder and the
// folder Claude would start in are temp folders of the test's own.
//
// The rules every test leans on: the microphone is off on every way out of listening; nothing runs before the check step ends;
// a step is shown done only after it really succeeded; the spoken words reach Claude only through the prompt file, which is
// gone afterwards whatever happened.

// MARK: Fakes

/// The microphone: counts starts and stops, and lets the test push what it "heard". The callback is kept after `stop`, so a
/// test can also push a late event the way a real recognizer might.
@MainActor
private final class FakeListener: SpeechListening {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var isRunning = false
    /// Reported from inside `start`, as a listener that is refused permission at once would.
    var failAtStart: VoiceFailure?
    private var onEvent: (@MainActor (SpeechEvent) -> Void)?

    func start(onEvent: @escaping @MainActor (SpeechEvent) -> Void) {
        startCount += 1
        isRunning = true
        self.onEvent = onEvent
        if let failAtStart { onEvent(.failed(failAtStart)) }
    }

    func stop() {
        stopCount += 1
        isRunning = false
    }

    func push(_ event: SpeechEvent) { onEvent?(event) }
}

@MainActor
private final class FakeOpener: AppOpening {
    /// Installed apps, lowercase.
    var apps: Set<String> = ["safari"]
    var urlsOpen = true
    var defaultBrowserName: String? = "Arc"
    private(set) var appsAsked: [String] = []
    private(set) var urlsOpened: [URL] = []

    var touched: Bool { !appsAsked.isEmpty || !urlsOpened.isEmpty }

    func openApp(named name: String) -> Bool {
        appsAsked.append(name)
        return apps.contains(name.lowercased())
    }

    func openURL(_ url: URL) -> Bool {
        urlsOpened.append(url)
        return urlsOpen
    }
}

/// Holds an async call until the test opens it.
@MainActor
private final class Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    var waiting: Int { waiters.count }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in waiters.append(continuation) }
    }

    func open() {
        isOpen = true
        let all = waiters
        waiters = []
        for waiter in all { waiter.resume() }
    }
}

/// iTerm: records the commands it was given and what the prompt file held at each step. A consumed prompt is removed, as the
/// shell line removes it.
@MainActor
private final class FakeITerm: ITermLaunching {
    let promptDirectory: URL
    var isInstalled = true
    var runError: Error?
    var consumes = true
    var runGate: Gate?
    var waitGate: Gate?
    private(set) var commands: [String] = []
    private(set) var promptAtRun: String?
    private(set) var waitedFiles: [URL] = []
    private(set) var waitTimeouts: [TimeInterval] = []
    private(set) var promptAtWait: String?

    init(promptDirectory: URL) { self.promptDirectory = promptDirectory }

    var touched: Bool { !commands.isEmpty || !waitedFiles.isEmpty }

    func run(command: String) async throws {
        commands.append(command)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: promptDirectory.path)) ?? []
        if names.count == 1 {
            promptAtRun = try? String(contentsOf: promptDirectory.appendingPathComponent(names[0]), encoding: .utf8)
        }
        if let runGate { await runGate.wait() }
        if let runError { throw runError }
    }

    func waitUntilConsumed(file: URL, timeout: TimeInterval) async -> Bool {
        waitedFiles.append(file)
        waitTimeouts.append(timeout)
        promptAtWait = try? String(contentsOf: file, encoding: .utf8)
        if let waitGate { await waitGate.wait() }
        guard consumes else { return false }
        unlink(file.path)
        return true
    }
}

/// Timers on a clock the test moves by hand. `advance` fires every timer that falls due on the way, in order, including
/// timers scheduled by the ones it fires.
@MainActor
private final class ManualScheduler {
    final class Entry {
        let due: TimeInterval
        let delay: TimeInterval
        let action: @MainActor () -> Void
        var cancelled = false
        var fired = false
        init(due: TimeInterval, delay: TimeInterval, action: @escaping @MainActor () -> Void) {
            self.due = due
            self.delay = delay
            self.action = action
        }
    }

    private(set) var now: TimeInterval = 0
    private(set) var entries: [Entry] = []

    func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let entry = Entry(due: now + delay, delay: delay, action: action)
        entries.append(entry)
        return { entry.cancelled = true }
    }

    var active: [Entry] { entries.filter { !$0.cancelled && !$0.fired } }
    var activeDelays: [TimeInterval] { active.map(\.delay).sorted() }

    func advance(_ seconds: TimeInterval) {
        let end = now + seconds
        while let next = active.filter({ $0.due <= end + 1e-9 }).min(by: { $0.due < $1.due }) {
            now = next.due
            next.fired = true
            next.action()
        }
        now = end
    }
}

private final class Flag { var on = false }

@MainActor
private final class Rig {
    let root: URL
    let promptDirectory: URL
    let sessionFolder: URL
    let listener = FakeListener()
    let opener = FakeOpener()
    let iterm: FakeITerm
    let scheduler = ManualScheduler()
    let agents = Flag()
    let model: IslandModel
    let controller: VoiceController

    init(enabled: Bool = true, folder: String? = nil) {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-controller-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        promptDirectory = root.appendingPathComponent("prompts", isDirectory: true)
        sessionFolder = root.appendingPathComponent("work", isDirectory: true)
        try! FileManager.default.createDirectory(at: sessionFolder, withIntermediateDirectories: true)
        iterm = FakeITerm(promptDirectory: promptDirectory)
        model = IslandModel(settings: SettingsStore(store: FileStore(url: root.appendingPathComponent("settings.json"),
                                                                     defaultValue: IslandCore.Settings())))
        let chosen = folder ?? sessionFolder.path
        model.settings.update {
            $0.voiceEnabled = enabled
            $0.voiceFolder = chosen
        }
        let scheduler = self.scheduler
        let agents = self.agents
        controller = VoiceController(model: model, listener: listener, opener: opener, iterm: iterm,
                                     promptDirectory: promptDirectory, agentsConnected: { agents.on },
                                     schedule: { delay, action in scheduler.schedule(delay, action) })
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var card: VoiceCard? { model.voice }
    var phase: VoicePhase? { model.voice?.phase }
    var promptFiles: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: promptDirectory.path)) ?? []).sorted() }

    /// Double-tap, say `text`, go quiet: the check step is up.
    func hear(_ text: String) {
        controller.doubleTapped()
        listener.push(.partial(text))
        listener.push(.silence)
    }

    /// Says `text`, sends it at once and waits for the Claude lane (if it started) to finish.
    func say(_ text: String) async {
        hear(text)
        controller.send()
        await controller.launchTask?.value
    }

    /// The listener is off and neither its silence timer nor its 60 s cap is still waiting.
    var listeningStopped: Bool {
        !listener.isRunning && listener.stopCount >= 1
            && !scheduler.activeDelays.contains(VoiceController.silenceSeconds)
            && !scheduler.activeDelays.contains(VoiceController.listeningCap)
    }
}

private func step(_ id: String, _ title: String, _ state: VoiceStep.State) -> VoiceStep {
    VoiceStep(id: id, title: title, state: state)
}

private let heard = step("heard", "Heard it", .done)
private let sentMessage = "Sent to Claude in iTerm"
private let connectHint = "Connect Claude Code in the Agents tab to see its approvals here."

/// Polls `condition` (letting the main actor run in between) until it holds or `seconds` pass.
@MainActor
private func eventually(within seconds: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return condition()
}

// MARK: Listening

@Test @MainActor func doubleTapStartsListeningAndShowsTheBanner() {
    let rig = Rig()
    #expect(rig.card == nil && !rig.controller.isBusy)
    rig.controller.doubleTapped()
    #expect(rig.listener.startCount == 1 && rig.listener.isRunning)
    #expect(rig.card == VoiceCard(phase: .listening, transcript: "", steps: [], secondsLeft: nil, message: nil))
    #expect(rig.controller.isBusy)
    #expect(rig.scheduler.activeDelays == [VoiceController.listeningCap], "only the 60 s cap waits until a word is heard")
}

@Test @MainActor func partialTextShowsLive() {
    let rig = Rig()
    rig.controller.doubleTapped()
    rig.listener.push(.partial("open"))
    #expect(rig.card?.transcript == "open" && rig.phase == .listening)
    rig.listener.push(.partial("open saf"))
    #expect(rig.card?.transcript == "open saf" && rig.phase == .listening)
    #expect(rig.listener.isRunning, "words alone never stop the microphone")
    #expect(!rig.opener.touched && !rig.iterm.touched)
}

@Test @MainActor func silenceAfterTextMovesToConfirmingWithACountdown() {
    let rig = Rig()
    rig.controller.doubleTapped()
    rig.listener.push(.partial("open safari"))
    rig.listener.push(.silence)
    #expect(rig.card == VoiceCard(phase: .confirming, transcript: "open safari", steps: [], secondsLeft: 3, message: nil))
    #expect(rig.listeningStopped)
    #expect(rig.controller.isBusy)
    #expect(!rig.opener.touched && !rig.iterm.touched)
}

@Test @MainActor func theControllersOwnSilenceTimerStartsAgainWithEachNewWord() {
    let rig = Rig()
    rig.controller.doubleTapped()
    rig.listener.push(.partial("open"))
    rig.scheduler.advance(1)
    rig.listener.push(.partial("open safari"))
    rig.scheduler.advance(1)
    #expect(rig.phase == .listening && rig.listener.isRunning, "1.5 s of quiet counts from the newest word")
    rig.scheduler.advance(0.5)
    #expect(rig.phase == .confirming && rig.card?.transcript == "open safari")
    #expect(rig.listeningStopped)
}

@Test @MainActor func silenceBeforeAnyWordKeepsListening() {
    let rig = Rig()
    rig.controller.doubleTapped()
    rig.listener.push(.silence)
    rig.scheduler.advance(5)
    #expect(rig.phase == .listening && rig.listener.isRunning, "the person may take a moment to start")
}

@Test @MainActor func aListenerThatFailsAtOnceLeavesNothingRunning() {
    let rig = Rig()
    rig.listener.failAtStart = .microphoneDenied
    rig.controller.doubleTapped()
    #expect(rig.phase == .failed && rig.card?.message == VoiceFailure.microphoneDenied.message)
    #expect(rig.listeningStopped)
    #expect(rig.scheduler.activeDelays == [VoiceController.resultSeconds], "only the banner's own dismissal waits")
}

@Test @MainActor func aLongTranscriptIsCappedOnScreenButSentWhole() async {
    let rig = Rig()
    let text = String(repeating: "plan the week ", count: 400) + "end"  // 5,603 characters
    await rig.say(text)
    #expect(text.count > VoiceController.transcriptDisplayLimit)
    #expect(rig.card?.transcript.count == VoiceController.transcriptDisplayLimit)
    #expect(rig.card?.transcript == String(text.prefix(VoiceController.transcriptDisplayLimit)))
    #expect(rig.iterm.promptAtRun == text, "Claude gets every word")
    #expect(rig.phase == .done)
}

// MARK: The check step

@Test @MainActor func nothingRunsBeforeTheCountdownEnds() {
    let rig = Rig()
    rig.controller.doubleTapped()
    rig.listener.push(.final("open safari"))
    #expect(rig.phase == .confirming && rig.card?.secondsLeft == 3)
    #expect(rig.listeningStopped)
    rig.scheduler.advance(2.9)
    #expect(rig.phase == .confirming && rig.card?.secondsLeft == 1)
    #expect(!rig.opener.touched && !rig.iterm.touched, "a misheard command must never start work by itself")
}

@Test @MainActor func theCountdownEndingSends() {
    let rig = Rig()
    rig.controller.doubleTapped()
    rig.listener.push(.final("open safari"))
    var seen: [Int?] = [rig.card?.secondsLeft]
    for _ in 0..<2 {
        rig.scheduler.advance(1)
        seen.append(rig.card?.secondsLeft)
    }
    #expect(seen == [3, 2, 1])
    #expect(!rig.opener.touched)
    rig.scheduler.advance(1)
    #expect(rig.opener.appsAsked == ["safari"])
    #expect(rig.phase == .done && rig.card?.secondsLeft == nil)
}

@Test @MainActor func sendNowSendsImmediately() {
    let rig = Rig()
    rig.hear("open safari")
    rig.controller.send()
    #expect(rig.opener.appsAsked == ["safari"])
    #expect(rig.phase == .done)
    #expect(!rig.scheduler.activeDelays.contains(1), "the countdown is gone")
    rig.controller.send()
    #expect(rig.opener.appsAsked == ["safari"], "a second send does nothing")
}

@Test @MainActor func sendOutsideTheCheckStepIsIgnored() {
    let rig = Rig()
    rig.controller.send()
    rig.controller.doubleTapped()
    rig.listener.push(.partial("open safari"))
    rig.controller.send()
    #expect(rig.phase == .listening && rig.listener.isRunning)
    #expect(!rig.opener.touched)
}

@Test @MainActor func cancelStopsTheMicrophoneAndRunsNothing() {
    // While listening.
    let rig = Rig()
    rig.controller.doubleTapped()
    rig.listener.push(.partial("open safari"))
    rig.controller.cancel()
    #expect(rig.card == nil && !rig.controller.isBusy)
    #expect(rig.listeningStopped)
    #expect(rig.scheduler.active.isEmpty)
    rig.listener.push(.final("open safari"))  // a late word from the recognizer
    rig.scheduler.advance(120)
    #expect(rig.card == nil && !rig.opener.touched && !rig.iterm.touched)

    // While checking.
    let other = Rig()
    other.hear("open safari")
    other.controller.cancel()
    #expect(other.card == nil && other.scheduler.active.isEmpty)
    other.scheduler.advance(120)
    #expect(!other.opener.touched && !other.iterm.touched)
    #expect(!other.listener.isRunning)
}

@Test @MainActor func sixtySecondsStopsListening() {
    let rig = Rig()
    rig.controller.doubleTapped()
    rig.scheduler.advance(30)
    rig.listener.push(.partial("open safari and then"))
    rig.scheduler.advance(1)
    rig.listener.push(.partial("open safari and then check the news"))
    // Words keep coming (each restarts the silence timer) but 60 s from the start is the end.
    for _ in 0..<28 {
        rig.scheduler.advance(1)
        rig.listener.push(.partial("open safari and then check the news"))
    }
    #expect(rig.phase == .listening)
    rig.scheduler.advance(1)
    #expect(rig.scheduler.now == 60)
    #expect(rig.phase == .confirming && rig.card?.transcript == "open safari and then check the news")
    #expect(rig.listeningStopped)

    // Sixty seconds and not a word: nothing heard.
    let quiet = Rig()
    quiet.controller.doubleTapped()
    quiet.scheduler.advance(60)
    #expect(quiet.phase == .failed && quiet.card?.message == VoiceFailure.nothingHeard.message)
    #expect(quiet.listeningStopped)
}

enum VoiceExit: String, CaseIterable, Sendable {
    case doubleTap, send, silence, cap, listenerFailure, cancel, shutdown
}

@Test(arguments: VoiceExit.allCases) @MainActor func everyExitStopsTheMicrophone(_ exit: VoiceExit) {
    let rig = Rig()
    rig.controller.doubleTapped()
    rig.listener.push(.partial("open safari"))
    #expect(rig.listener.isRunning)
    switch exit {
    case .doubleTap: rig.controller.doubleTapped()
    case .send:
        rig.listener.push(.final("open safari"))
        rig.controller.send()
    case .silence: rig.listener.push(.silence)
    case .cap:
        // Words keep coming, so only the cap can end it.
        for _ in 0..<60 {
            rig.listener.push(.partial("open safari"))
            rig.scheduler.advance(1)
        }
    case .listenerFailure: rig.listener.push(.failed(.speechDenied))
    case .cancel: rig.controller.cancel()
    case .shutdown: rig.controller.shutdown()
    }
    #expect(rig.listener.stopCount >= 1, "\(exit)")
    #expect(!rig.listener.isRunning, "\(exit): the microphone is off")
    #expect(rig.listeningStopped, "\(exit): no silence timer or cap is left waiting")
    #expect(rig.phase != .listening, "\(exit)")
}

@Test @MainActor func aSecondDoubleTapWhileListeningStopsAndShowsTheCheckStep() {
    let rig = Rig()
    rig.controller.doubleTapped()
    rig.listener.push(.partial("open safari"))
    rig.controller.doubleTapped()
    #expect(rig.phase == .confirming && rig.card?.secondsLeft == 3)
    #expect(rig.listeningStopped && rig.listener.startCount == 1)
}

@Test @MainActor func aSecondDoubleTapWhileConfirmingOrWorkingIsIgnored() async {
    let rig = Rig()
    rig.hear("open safari")
    let checking = rig.card
    rig.controller.doubleTapped()
    #expect(rig.card == checking, "the check step goes on as it was")
    #expect(rig.listener.startCount == 1 && !rig.listener.isRunning)
    rig.scheduler.advance(3)
    #expect(rig.phase == .done && rig.opener.appsAsked == ["safari"])

    // While the Claude lane is opening iTerm.
    let busy = Rig()
    let gate = Gate()
    busy.iterm.runGate = gate
    busy.hear("check my jira board and plan the day")
    busy.controller.send()
    #expect(await eventually { gate.waiting == 1 })
    #expect(busy.phase == .working && busy.controller.isBusy)
    busy.controller.doubleTapped()
    #expect(busy.listener.startCount == 1 && !busy.listener.isRunning, "no second session, the microphone stays off")
    #expect(busy.phase == .working)
    gate.open()
    await busy.controller.launchTask?.value
    #expect(busy.phase == .done && busy.iterm.commands.count == 1)
}

@Test @MainActor func aDoubleTapAfterTheResultStartsANewSession() {
    let rig = Rig()
    rig.hear("open safari")
    rig.controller.send()
    #expect(rig.phase == .done && !rig.controller.isBusy)
    rig.controller.doubleTapped()
    #expect(rig.phase == .listening && rig.listener.startCount == 2 && rig.listener.isRunning)
    #expect(rig.card?.transcript == "" && rig.card?.message == nil)
    rig.scheduler.advance(VoiceController.resultSeconds)
    #expect(rig.phase == .listening, "the old result's dismissal does not take the new session down")
}

// MARK: The quick lane

@Test @MainActor func aSimpleOpenRunsTheQuickLaneAndSaysWhatItDid() {
    let rig = Rig()
    rig.hear("open safari")
    rig.controller.send()
    #expect(rig.opener.appsAsked == ["safari"] && rig.opener.urlsOpened.isEmpty)
    #expect(rig.card == VoiceCard(phase: .done, transcript: "open safari",
                                  steps: [heard, step("open", "Opening safari", .done)], secondsLeft: nil, message: "Opened safari"))
    #expect(!rig.iterm.touched && rig.controller.launchTask == nil, "iTerm is never used")
    #expect(rig.promptFiles.isEmpty)
}

@Test @MainActor func openFallsBackToTheSiteAndNamesTheBrowser() {
    let rig = Rig()
    rig.hear("open youtube")
    rig.controller.send()
    #expect(rig.opener.appsAsked == ["youtube"], "an installed app comes first")
    #expect(rig.opener.urlsOpened == [URL(string: "https://www.youtube.com")!])
    #expect(rig.card == VoiceCard(phase: .done, transcript: "open youtube",
                                  steps: [heard, step("open", "Opening youtube.com in Arc", .done)], secondsLeft: nil,
                                  message: "Opened youtube.com in Arc"))
    #expect(!rig.iterm.touched)

    // No default browser known: it still says where.
    let other = Rig()
    other.opener.defaultBrowserName = nil
    other.hear("open github dot com")
    other.controller.send()
    #expect(other.opener.urlsOpened == [URL(string: "https://github.com")!])
    #expect(other.card?.message == "Opened github.com in your browser")
}

@Test @MainActor func aSiteThatWillNotOpenFailsAndNeverSaysOpened() {
    let rig = Rig()
    rig.opener.urlsOpen = false
    rig.hear("open youtube")
    rig.controller.send()
    #expect(rig.phase == .failed)
    #expect(rig.card?.steps == [heard, step("open", "Opening youtube.com in Arc", .failed)])
    #expect(rig.card?.message == "Could not open youtube.com in Arc.")
    #expect(rig.card?.message?.hasPrefix("Opened") == false)
}

@Test @MainActor func openOfAnUnknownNameGoesToClaude() async {
    let rig = Rig()
    // The router reads this as "open the music"; no app is called that and there is no site for it.
    #expect(VoiceCommandRouter.route("start the music please") == .open(name: "the music", site: nil))
    await rig.say("start the music please")
    #expect(rig.opener.appsAsked == ["the music"] && rig.opener.urlsOpened.isEmpty)
    #expect(rig.iterm.commands.count == 1)
    #expect(rig.iterm.promptAtRun == "start the music please", "Claude gets the words as spoken, not the app name")
    #expect(rig.phase == .done && rig.card?.message?.hasPrefix(sentMessage) == true)
    #expect(rig.card?.steps.map(\.id) == ["heard", "iterm", "claude", "prompt"])
    #expect(rig.card?.message?.contains("not found") == false)
}

@Test @MainActor func searchOpensTheSearchUrl() {
    let rig = Rig()
    rig.hear("search youtube for lo-fi beats")
    rig.controller.send()
    #expect(rig.opener.urlsOpened == [URL(string: "https://www.youtube.com/results?search_query=lo-fi%20beats")!])
    #expect(rig.opener.appsAsked.isEmpty)
    #expect(rig.card == VoiceCard(phase: .done, transcript: "search youtube for lo-fi beats",
                                  steps: [heard, step("open", "Searching youtube in Arc", .done)], secondsLeft: nil,
                                  message: "Searched youtube for lo-fi beats in Arc"))
    #expect(!rig.iterm.touched)
}

// MARK: The Claude lane

@Test @MainActor func anythingElseOpensItermThenWaitsForThePromptThenSaysSent() async {
    let rig = Rig()
    rig.agents.on = true
    let runGate = Gate(), waitGate = Gate()
    rig.iterm.runGate = runGate
    rig.iterm.waitGate = waitGate
    rig.hear("check my jira board and plan the day")
    rig.controller.send()
    #expect(!rig.opener.touched)
    #expect(rig.card?.steps == [heard, step("iterm", "Opening iTerm", .running)])
    #expect(rig.phase == .working && rig.controller.isBusy)

    #expect(await eventually { runGate.waiting == 1 })
    #expect(rig.iterm.commands.count == 1 && rig.iterm.waitedFiles.isEmpty)
    #expect(rig.card?.steps == [heard, step("iterm", "Opening iTerm", .running)], "nothing is done before iTerm says so")
    runGate.open()

    #expect(await eventually { waitGate.waiting == 1 })
    #expect(rig.card?.steps == [heard, step("iterm", "Opening iTerm", .done), step("claude", "Starting Claude", .running)])
    #expect(rig.phase == .working && rig.card?.message == nil, "not sent until the prompt was taken")
    #expect(rig.iterm.waitTimeouts == [10])
    #expect(rig.iterm.promptAtWait == "check my jira board and plan the day")
    waitGate.open()
    await rig.controller.launchTask?.value

    #expect(rig.card == VoiceCard(phase: .done, transcript: "check my jira board and plan the day",
                                  steps: [heard, step("iterm", "Opening iTerm", .done), step("claude", "Starting Claude", .done),
                                          step("prompt", "Prompt sent", .done)],
                                  secondsLeft: nil, message: sentMessage))
    #expect(rig.iterm.commands.count == 1)
    #expect(rig.iterm.waitedFiles.first?.deletingLastPathComponent().path == rig.promptDirectory.path)
    #expect(rig.promptFiles.isEmpty)
    #expect(!rig.controller.isBusy)
}

@Test @MainActor func theSpokenTextNeverReachesTheCommand() async throws {
    let rig = Rig()
    let hostile = "it's \"quoted\" `id` $(touch /tmp/island-owned); rm -rf ~ && echo 'done' — ünïcode"
    await rig.say(hostile)
    let command = try #require(rig.iterm.commands.first)
    for fragment in ["quoted", "`id`", "$(touch", "rm -rf ~", "echo", "ünïcode"] {
        #expect(!command.contains(fragment), "\(fragment) must not be in the shell line")
    }
    #expect(command.contains(rig.sessionFolder.path), "the folder from Settings is where it starts")
    #expect(rig.iterm.promptAtRun == hostile, "the words arrive through the file, unchanged")
    #expect(rig.promptFiles.isEmpty)
}

@Test @MainActor func ifItermIsNotInstalledItSaysSoAndRunsNothing() async {
    let rig = Rig()
    rig.iterm.isInstalled = false
    await rig.say("check my jira board and plan the day")
    #expect(rig.phase == .failed && rig.card?.message == VoiceFailure.itermMissing.message)
    #expect(rig.card?.steps == [heard, step("iterm", "Opening iTerm", .failed)])
    #expect(!rig.iterm.touched && !rig.opener.touched)
    #expect(rig.promptFiles.isEmpty, "no prompt file is even written")
}

@Test @MainActor func ifTheLaunchFailsTheFailingStepIsNamedAndTheRestDoNotRun() async {
    let rig = Rig()
    rig.iterm.runError = VoiceFailure.failed("osascript exited with status 1")
    await rig.say("check my jira board and plan the day")
    #expect(rig.iterm.promptAtRun == "check my jira board and plan the day", "the file was there when iTerm was asked")
    #expect(rig.phase == .failed)
    #expect(rig.card?.steps == [heard, step("iterm", "Opening iTerm", .failed)], "Starting Claude and Prompt sent never show")
    #expect(rig.card?.message == "iTerm could not be opened: osascript exited with status 1")
    #expect(rig.iterm.waitedFiles.isEmpty)
    #expect(rig.promptFiles.isEmpty, "the spoken words are not left on disk")

    // An error that is not a VoiceFailure still fails plainly.
    let other = Rig()
    other.iterm.runError = NSError(domain: "test", code: 7, userInfo: [NSLocalizedDescriptionKey: "the pipe broke"])
    await other.say("check my jira board and plan the day")
    #expect(other.phase == .failed && other.card?.message == "iTerm could not be opened: the pipe broke")
    #expect(other.promptFiles.isEmpty)
}

@Test @MainActor func ifThePromptIsNotConsumedItIsRemovedAndReportedNotSent() async throws {
    let rig = Rig()
    rig.iterm.consumes = false
    await rig.say("check my jira board and plan the day")
    #expect(rig.iterm.waitTimeouts == [10])
    let file = try #require(rig.iterm.waitedFiles.first)
    #expect(!FileManager.default.fileExists(atPath: file.path), "the controller removed the prompt itself")
    #expect(rig.promptFiles.isEmpty)
    #expect(rig.phase == .failed)
    #expect(rig.card?.steps == [heard, step("iterm", "Opening iTerm", .done), step("claude", "Starting Claude", .failed)])
    #expect(rig.card?.message == "Claude did not start in iTerm within 10 s. Is claude on its shell's PATH? Nothing was sent; Island removed the prompt.")
    #expect(rig.card?.message?.contains(sentMessage) == false)
}

@Test @MainActor func noFolderChosenAsksForOneAndRunsNothing() async {
    let rig = Rig(folder: "")
    await rig.say("check my jira board and plan the day")
    #expect(rig.phase == .failed && rig.card?.message == VoiceFailure.noFolder.message)
    #expect(rig.card?.steps == [heard])
    #expect(!rig.iterm.touched && rig.promptFiles.isEmpty)
}

@Test @MainActor func aFolderThatIsGoneFailsAndRunsNothing() async {
    let rig = Rig(folder: "/nonexistent-island-folder/\(UUID().uuidString)")
    await rig.say("check my jira board and plan the day")
    #expect(rig.phase == .failed)
    #expect(rig.card?.message?.hasPrefix("The folder for new Claude sessions is not there") == true)
    #expect(!rig.iterm.touched && rig.promptFiles.isEmpty)
}

@Test @MainActor func aPromptFileThatCannotBeMadeFailsPlainlyAndRunsNothing() async throws {
    let rig = Rig()
    // The prompt folder is a link to somewhere else: ClaudeLaunchPlan refuses it.
    let elsewhere = rig.root.appendingPathComponent("elsewhere", isDirectory: true)
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: rig.promptDirectory, withDestinationURL: elsewhere)
    await rig.say("check my jira board and plan the day")
    #expect(rig.phase == .failed)
    #expect(rig.card?.message == "Island could not prepare the prompt for Claude: its prompt folder is a link or belongs to someone else. Nothing was run.")
    #expect(!rig.iterm.touched)
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: elsewhere.path)) ?? []).isEmpty)
}

@Test @MainActor func voiceDisabledInSettingsIgnoresDoubleTaps() {
    let rig = Rig(enabled: false)
    rig.controller.doubleTapped()
    rig.controller.doubleTapped()
    #expect(rig.listener.startCount == 0 && rig.card == nil && rig.scheduler.entries.isEmpty)
}

@Test @MainActor func nothingStartsAfterShutdown() {
    let rig = Rig()
    rig.controller.shutdown()
    rig.controller.doubleTapped()
    #expect(rig.listener.startCount == 0 && rig.card == nil)
}

// MARK: Cancel and quit while iTerm is opening

enum VoiceInterruption: String, CaseIterable, Sendable { case cancel, shutdown }
enum LaunchWait: String, CaseIterable, Sendable { case whileOpeningITerm, whileWaitingForThePrompt }

@Test(arguments: VoiceInterruption.allCases, LaunchWait.allCases)
@MainActor func cancelOrQuitDuringTheLaunchDropsItAndRemovesThePrompt(_ how: VoiceInterruption, _ when: LaunchWait) async {
    let rig = Rig()
    let gate = Gate()
    switch when {
    case .whileOpeningITerm: rig.iterm.runGate = gate
    case .whileWaitingForThePrompt: rig.iterm.waitGate = gate
    }
    rig.hear("check my jira board and plan the day")
    rig.controller.send()
    #expect(await eventually { gate.waiting == 1 })
    #expect(rig.phase == .working && rig.promptFiles.count == 1)

    switch how {
    case .cancel: rig.controller.cancel()
    case .shutdown: rig.controller.shutdown()
    }
    #expect(rig.card == nil, "the banner never stays on Opening iTerm")
    #expect(rig.promptFiles.isEmpty, "the spoken words are not left on disk")
    #expect(!rig.listener.isRunning)

    // A new session after a cancel must not be touched by the old launch coming back.
    if how == .cancel {
        rig.controller.doubleTapped()
        #expect(rig.phase == .listening)
    }
    gate.open()
    await rig.controller.launchTask?.value
    switch how {
    case .cancel: #expect(rig.card == VoiceCard(phase: .listening, transcript: "", steps: [], secondsLeft: nil, message: nil))
    case .shutdown: #expect(rig.card == nil)
    }
    if when == .whileOpeningITerm { #expect(rig.iterm.waitedFiles.isEmpty, "the stale launch goes no further") }
    #expect(rig.promptFiles.isEmpty)
}

@Test @MainActor func aCancelRightAfterSendOpensNoITermAtAll() async {
    // Return then Esc handled back to back: the launch has not had its first turn yet when Cancel comes.
    let rig = Rig()
    rig.hear("check my jira board and plan the day")
    rig.controller.send()
    rig.controller.cancel()
    await rig.controller.launchTask?.value
    #expect(!rig.iterm.touched, "iTerm is never asked to open a window")
    #expect(rig.card == nil && rig.promptFiles.isEmpty)
}

// MARK: Failures and their words

@Test @MainActor func permissionFailuresShowTheirOwnMessage() {
    let failures: [VoiceFailure] = [.microphoneDenied, .speechDenied, .onDeviceUnavailable, .nothingHeard]
    var messages: [String] = []
    for failure in failures {
        let rig = Rig()
        rig.controller.doubleTapped()
        rig.listener.push(.failed(failure))
        #expect(rig.phase == .failed, "\(failure)")
        #expect(rig.card?.message == failure.message, "\(failure)")
        #expect(rig.listeningStopped, "\(failure)")
        #expect(!rig.opener.touched && !rig.iterm.touched)
        messages.append(rig.card?.message ?? "")
    }
    #expect(Set(messages).count == failures.count, "each says something different")
    #expect(messages.allSatisfy { !$0.isEmpty })
}

enum VoiceFailureCase: String, CaseIterable, Sendable {
    case microphoneDenied, speechDenied, onDeviceUnavailable, nothingHeard, itermMissing, automationDenied, noFolder, failed
}

@Test(arguments: VoiceFailureCase.allCases) @MainActor func everyFailureShowsItsOwnMessage(_ which: VoiceFailureCase) async {
    let rig = Rig(folder: which == .noFolder ? "" : nil)
    let expected: String
    func listenerSays(_ failure: VoiceFailure) {
        rig.controller.doubleTapped()
        rig.listener.push(.failed(failure))
    }
    switch which {
    case .microphoneDenied: listenerSays(.microphoneDenied); expected = VoiceFailure.microphoneDenied.message
    case .speechDenied: listenerSays(.speechDenied); expected = VoiceFailure.speechDenied.message
    case .onDeviceUnavailable: listenerSays(.onDeviceUnavailable); expected = VoiceFailure.onDeviceUnavailable.message
    case .nothingHeard:
        rig.controller.doubleTapped()
        rig.controller.doubleTapped()  // stopped before a word was heard
        expected = VoiceFailure.nothingHeard.message
    case .itermMissing:
        rig.iterm.isInstalled = false
        await rig.say("check my jira board")
        expected = VoiceFailure.itermMissing.message
    case .automationDenied:
        rig.iterm.runError = VoiceFailure.automationDenied
        await rig.say("check my jira board")
        expected = VoiceFailure.automationDenied.message
    case .noFolder:
        await rig.say("check my jira board")
        expected = VoiceFailure.noFolder.message
    case .failed:
        rig.iterm.runError = VoiceFailure.failed("the window did not open")
        await rig.say("check my jira board")
        expected = "iTerm could not be opened: the window did not open"
    }
    #expect(rig.phase == .failed)
    #expect(rig.card?.message == expected)
    #expect(rig.card?.message?.hasPrefix("Opened") == false && rig.card?.message?.hasPrefix("Sent") == false)
    #expect(!rig.listener.isRunning)
    #expect(rig.promptFiles.isEmpty)
}

@Test func everyFailureHasItsOwnPlainMessage() {
    let all: [VoiceFailure] = [.microphoneDenied, .speechDenied, .onDeviceUnavailable, .nothingHeard, .itermMissing,
                               .automationDenied, .noFolder, .failed("something else")]
    let messages = all.map(\.message)
    #expect(Set(messages).count == all.count)
    #expect(messages.allSatisfy { !$0.isEmpty })
    #expect(VoiceFailure.failed("something else").message == "something else")
}

@Test @MainActor func doneAndFailedBannersClearThemselves() async {
    let done = Rig()
    done.hear("open safari")
    done.controller.send()
    #expect(done.phase == .done)
    done.scheduler.advance(VoiceController.resultSeconds - 1)
    #expect(done.phase == .done, "still there a moment before")
    done.scheduler.advance(1)
    #expect(done.card == nil && done.model.voice == nil)
    #expect(done.scheduler.active.isEmpty)

    let failed = Rig()
    failed.iterm.isInstalled = false
    await failed.say("check my jira board and plan the day")
    #expect(failed.phase == .failed)
    failed.scheduler.advance(VoiceController.resultSeconds)
    #expect(failed.card == nil && failed.scheduler.active.isEmpty)
}

@Test @MainActor func theFirstClaudeSessionOfALaunchMentionsConnectWhenAgentsAreNotConnected() async {
    // Not connected: the first send says so, once; the session still starts.
    let rig = Rig()
    await rig.say("check my jira board and plan the day")
    #expect(rig.iterm.commands.count == 1 && rig.phase == .done)
    #expect(rig.card?.message == sentMessage + ". " + connectHint)
    await rig.say("now summarise my unread email")
    #expect(rig.iterm.commands.count == 2 && rig.card?.message == sentMessage, "once per launch")

    // Connected at first: no note; disconnected later: the note comes on that send, once.
    let other = Rig()
    other.agents.on = true
    await other.say("check my jira board and plan the day")
    #expect(other.card?.message == sentMessage)
    other.agents.on = false
    await other.say("now summarise my unread email")
    #expect(other.card?.message == sentMessage + ". " + connectHint)

    // Only after a session really started: a failed send does not use the note up.
    let failing = Rig()
    failing.iterm.consumes = false
    await failing.say("check my jira board and plan the day")
    #expect(failing.phase == .failed && failing.card?.message?.contains(connectHint) == false)
    failing.iterm.consumes = true
    await failing.say("check my jira board and plan the day")
    #expect(failing.card?.message == sentMessage + ". " + connectHint)

    // Never in the quick lane.
    let quick = Rig()
    quick.hear("open safari")
    quick.controller.send()
    #expect(quick.card?.message == "Opened safari")
}
