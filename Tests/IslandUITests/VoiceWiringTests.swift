import Darwin
import Foundation
import SwiftUI
import Testing
import IslandCore
@testable import IslandUI

// The voice assistant's wiring, tried with no keyboard permission, no microphone, no iTerm and no real timer: a fake Control
// monitor whose `start` answers as macOS would with or without Input Monitoring, a fake microphone, a manual clock for the retry
// and the banners, and a fake "Island became active". The Settings and the prompt folder are temp files of the test's own.
//
// The rules: the Control key is watched only while voice is on in Settings, following the switch live; switching it off stops
// the watching AND any session; a monitor that cannot start keeps trying (safe to repeat) and tells the person once why; the
// prompt folder's sweep removes only old plain files directly inside it; quitting stops everything.

// MARK: Fakes

/// Input Monitoring, as the fake monitor sees it. The test grants it whenever it likes.
private final class Permission { var granted: Bool; init(_ granted: Bool) { self.granted = granted } }

/// The Control monitor: `start` succeeds only with the permission granted (nothing is installed otherwise, like the real one), and
/// a double tap reaches the voice assistant only while it is installed.
@MainActor
private final class FakeTapSource: ControlTapSource {
    private let permission: Permission
    private let onDoubleTap: @MainActor () -> Void
    private(set) var startCalls = 0
    private(set) var stopCalls = 0
    private(set) var isInstalled = false

    init(permission: Permission, onDoubleTap: @escaping @MainActor () -> Void) {
        self.permission = permission
        self.onDoubleTap = onDoubleTap
    }

    func start() -> Bool {
        startCalls += 1
        if permission.granted { isInstalled = true }
        return isInstalled
    }

    func stop() {
        stopCalls += 1
        isInstalled = false
    }

    /// Control tapped twice.
    func doubleTap() {
        if isInstalled { onDoubleTap() }
    }
}

/// Every monitor the trigger asked for (it should ask for one).
@MainActor
private final class MadeSources { var all: [FakeTapSource] = [] }

@MainActor
private final class FakeListener: SpeechListening {
    private(set) var startCount = 0
    private(set) var isRunning = false
    private var onEvent: (@MainActor (SpeechEvent) -> Void)?
    func start(onEvent: @escaping @MainActor (SpeechEvent) -> Void) {
        startCount += 1
        isRunning = true
        self.onEvent = onEvent
    }
    func stop() { isRunning = false }
    /// What the microphone "heard".
    func push(_ event: SpeechEvent) { onEvent?(event) }
}

@MainActor
private final class NoOpener: AppOpening {
    func openApp(named: String) -> Bool { false }
    func openURL(_ url: URL) -> Bool { false }
    var defaultBrowserName: String? { nil }
}

@MainActor
private final class NoITerm: ITermLaunching {
    var isInstalled: Bool { false }
    func run(command: String) async throws { throw VoiceFailure.itermMissing }
    func waitUntilConsumed(file: URL, timeout: TimeInterval) async -> Bool { false }
}

/// iTerm played by `/bin/sh`: the line the controller would type is really run, with only `path` on PATH, and the prompt counts
/// as taken in time when its file is gone once the shell has finished.
@MainActor
private final class ShellITerm: ITermLaunching {
    let path: String
    let home: URL
    private(set) var commands: [String] = []

    init(path: String, home: URL) {
        self.path = path
        self.home = home
    }

    var isInstalled: Bool { true }

    func run(command: String) async throws {
        commands.append(command)
        let path = path
        let home = home
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.environment = ["PATH": path, "HOME": home.path]
            process.currentDirectoryURL = home
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
        }.value
    }

    func waitUntilConsumed(file: URL, timeout: TimeInterval) async -> Bool {
        !FileManager.default.fileExists(atPath: file.path)
    }
}

/// Timers on a clock the test moves by hand; `advance` fires, in order, every timer that falls due on the way (also the ones
/// those timers schedule).
@MainActor
private final class ManualScheduler {
    final class Entry {
        let due: TimeInterval
        let delay: TimeInterval
        let action: @MainActor () -> Void
        var done = false
        init(due: TimeInterval, delay: TimeInterval, action: @escaping @MainActor () -> Void) {
            self.due = due
            self.delay = delay
            self.action = action
        }
    }

    private(set) var now: TimeInterval = 0
    private var entries: [Entry] = []

    func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let entry = Entry(due: now + delay, delay: delay, action: action)
        entries.append(entry)
        return { entry.done = true }
    }

    /// The delays of the timers still waiting.
    var waiting: [TimeInterval] { entries.filter { !$0.done }.map(\.delay).sorted() }

    func advance(_ seconds: TimeInterval) {
        let end = now + seconds
        while let next = entries.filter({ !$0.done && $0.due <= end + 1e-9 }).min(by: { $0.due < $1.due }) {
            now = next.due
            next.done = true
            next.action()
        }
        now = end
    }
}

/// "Island became the active app", fired by the test.
@MainActor
private final class FakeActivations {
    private var actions: [Int: @MainActor () -> Void] = [:]
    private var nextID = 0
    var subscribers: Int { actions.count }

    func subscribe(_ action: @escaping @MainActor () -> Void) -> () -> Void {
        let id = nextID
        nextID += 1
        actions[id] = action
        return { [weak self] in self?.actions[id] = nil }
    }

    func fire() {
        for action in actions.values { action() }
    }
}

@MainActor
private final class Rig {
    let root: URL
    let settings: SettingsStore
    let model: IslandModel
    let permission: Permission
    let listener = FakeListener()
    let scheduler = ManualScheduler()
    let activations = FakeActivations()
    let made = MadeSources()
    let voice: VoiceController
    let trigger: VoiceTrigger

    init(enabled: Bool, granted: Bool = true, iterm: @MainActor (_ root: URL) -> ITermLaunching = { _ in NoITerm() }) {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-wiring-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        settings = SettingsStore(store: FileStore(url: root.appendingPathComponent("settings.json"), defaultValue: IslandCore.Settings()))
        settings.update { $0.voiceEnabled = enabled }
        model = IslandModel(settings: settings)
        permission = Permission(granted)
        let scheduler = self.scheduler
        voice = VoiceController(model: model, listener: listener, opener: NoOpener(), iterm: iterm(root),
                                promptDirectory: root.appendingPathComponent("prompts", isDirectory: true), agentsConnected: { true },
                                schedule: { delay, action in scheduler.schedule(delay, action) })
        let made = self.made
        let permission = self.permission
        let activations = self.activations
        trigger = VoiceTrigger(
            settings: settings, voice: voice,
            makeSource: { onDoubleTap in
                let source = FakeTapSource(permission: permission, onDoubleTap: onDoubleTap)
                made.all.append(source)
                return source
            },
            schedule: { delay, action in scheduler.schedule(delay, action) },
            activations: { action in activations.subscribe(action) })
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var source: FakeTapSource { made.all[0] }
    var promptDirectory: URL { root.appendingPathComponent("prompts", isDirectory: true) }
    var promptFiles: [String] { (try? FileManager.default.contentsOfDirectory(atPath: promptDirectory.path)) ?? [] }

    /// Double-tap, say `words`, go quiet, send at once, and wait for the Claude lane to come back.
    func sayAndSend(_ words: String) async {
        voice.doubleTapped()
        listener.push(.partial(words))
        listener.push(.silence)
        voice.send()
        await voice.launchTask?.value
    }
    var retryWaiting: Bool { scheduler.waiting.contains(VoiceTrigger.retrySeconds) }
    var noticeShows: Bool { model.voice?.message == VoiceTrigger.inputMonitoringNotice }
}

/// Polls `condition` (giving the main actor back in between, so a settings change can be followed) until it holds.
@MainActor
private func eventually(within seconds: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return condition()
}

/// Gives the main actor back a few times, so a settings change that changes nothing observable has been followed before the
/// test goes on (the trigger follows on the main actor, in the order the changes came).
@MainActor
private func letTheSwitchBeFollowed() async {
    for _ in 0..<20 { await Task.yield() }
}

private let noticeCard = VoiceCard(phase: .failed, transcript: "", steps: [], secondsLeft: nil, message: VoiceTrigger.inputMonitoringNotice,
                                   isNotice: true)

// MARK: Following the switch

@Test @MainActor func turningVoiceOnStartsTheControlMonitorAndOffStopsItAndCancelsASession() async {
    let rig = Rig(enabled: false)
    rig.trigger.start()
    #expect(rig.made.all.count == 1, "one monitor, made once")
    #expect(rig.source.startCalls == 0 && !rig.trigger.isWatching, "voice is off: nothing watches the Control key")

    rig.settings.update { $0.voiceEnabled = true }
    #expect(await eventually { rig.trigger.isWatching }, "switching voice on in Settings starts the monitor")
    #expect(rig.source.startCalls == 1 && rig.source.isInstalled)
    #expect(rig.model.voice == nil && !rig.retryWaiting, "it started: no notice, no retry")

    // The monitor's double tap is the voice assistant's.
    rig.source.doubleTap()
    #expect(rig.model.voice?.phase == .listening && rig.listener.isRunning)

    rig.settings.update { $0.voiceEnabled = false }
    #expect(await eventually { !rig.trigger.isWatching }, "switching it off stops the monitor")
    #expect(rig.source.stopCalls == 1 && !rig.source.isInstalled)
    #expect(rig.model.voice == nil && !rig.listener.isRunning, "and cancels the session: no banner, the microphone is off")

    // Back on: watched again. Other settings changing afterwards neither start nor stop it again.
    rig.settings.update { $0.voiceEnabled = true }
    #expect(await eventually { rig.trigger.isWatching })
    rig.settings.update { $0.hoverOpens.toggle() }
    await letTheSwitchBeFollowed()
    rig.settings.update { $0.voiceFolder = "/tmp" }
    await letTheSwitchBeFollowed()
    #expect(rig.trigger.isWatching && rig.source.startCalls == 2 && rig.source.stopCalls == 1, "one start per on, one stop per off")
    rig.settings.update { $0.voiceEnabled = false }
    #expect(await eventually { !rig.trigger.isWatching })
    #expect(rig.source.startCalls == 2 && rig.source.stopCalls == 2)
    #expect(rig.made.all.count == 1)
}

@Test @MainActor func anotherSettingChangingWhileWaitingForThePermissionDoesNotTryAgain() async {
    let rig = Rig(enabled: true, granted: false)
    rig.trigger.start()
    #expect(rig.source.startCalls == 1 && rig.retryWaiting)
    rig.settings.update { $0.hoverOpens.toggle() }
    await letTheSwitchBeFollowed()
    rig.settings.update { $0.voiceFolder = "/tmp" }
    await letTheSwitchBeFollowed()
    #expect(rig.source.startCalls == 1, "only the timer and Island becoming active try again, not every change of Settings")
    #expect(rig.retryWaiting && rig.activations.subscribers == 1)
}

@Test @MainActor func aRetryThatComesBeforeTheSwitchOffIsFollowedStartsNothing() async {
    let rig = Rig(enabled: true, granted: false)
    rig.trigger.start()
    rig.permission.granted = true
    // Switched off, and before the trigger has followed the change, the retry and Island becoming active both fire.
    rig.settings.update { $0.voiceEnabled = false }
    rig.activations.fire()
    rig.scheduler.advance(VoiceTrigger.retrySeconds)
    #expect(rig.source.startCalls == 1 && !rig.source.isInstalled, "a retry reads the switch as it is now")
    #expect(await eventually { rig.model.voice == nil })
    #expect(rig.source.startCalls == 1 && !rig.trigger.isWatching)
}

@Test @MainActor func voiceOnAtLaunchStartsTheMonitorAtOnce() {
    let rig = Rig(enabled: true)
    #expect(rig.made.all.count == 1 && rig.source.startCalls == 0, "made, but nothing is started before start()")
    rig.trigger.start()
    #expect(rig.trigger.isWatching && rig.source.startCalls == 1)
    rig.trigger.start()
    #expect(rig.source.startCalls == 1, "a second start() changes nothing")
}

// MARK: Input Monitoring not granted

@Test @MainActor func aMonitorThatCannotStartLeavesVoiceEnabledButTellsThePersonWhy() {
    let rig = Rig(enabled: true, granted: false)
    rig.trigger.start()
    #expect(rig.source.startCalls == 1 && !rig.trigger.isWatching)
    #expect(rig.settings.settings.voiceEnabled, "the switch stays on: it starts by itself once allowed")
    #expect(rig.model.voice == noticeCard, "a banner says why: \(String(describing: rig.model.voice))")
    let notice = VoiceTrigger.inputMonitoringNotice
    #expect(notice.contains("Input Monitoring") && notice.contains("System Settings"), "it names the permission and where to allow it")
    #expect(notice.contains("reopen Island"), "and the way out if allowing it is not enough")
    #expect(!rig.voice.isBusy && rig.listener.startCount == 0, "the notice is not a session and opened no microphone")
    #expect(rig.retryWaiting, "and it keeps trying")
}

@Test @MainActor func theRetryStopsOnceTheMonitorStartsAndADoubleTapThenWorks() {
    let rig = Rig(enabled: true, granted: false)
    rig.trigger.start()
    rig.scheduler.advance(VoiceTrigger.retrySeconds)
    #expect(rig.source.startCalls == 2 && !rig.trigger.isWatching, "tried again after \(VoiceTrigger.retrySeconds) s")
    #expect(rig.retryWaiting && rig.activations.subscribers == 1)

    rig.permission.granted = true
    rig.scheduler.advance(VoiceTrigger.retrySeconds)
    #expect(rig.source.startCalls == 3 && rig.trigger.isWatching, "started on the next try")
    #expect(!rig.retryWaiting && rig.activations.subscribers == 0, "nothing left waiting to try again")
    rig.scheduler.advance(120)
    rig.activations.fire()
    #expect(rig.source.startCalls == 3, "no more tries once it started")

    // A double tap works (the notice, if still up, is not a session in the way).
    rig.source.doubleTap()
    #expect(rig.model.voice?.phase == .listening && rig.listener.isRunning)
}

@Test @MainActor func theNoticeGoesAsSoonAsARetrySucceeds() {
    let rig = Rig(enabled: true, granted: false)
    rig.trigger.start()
    #expect(rig.noticeShows && rig.scheduler.waiting.contains(VoiceController.noticeSeconds))
    rig.permission.granted = true
    rig.scheduler.advance(VoiceTrigger.retrySeconds)                // started, before the notice's own 10 s were up
    #expect(rig.trigger.isWatching)
    #expect(rig.model.voice == nil && rig.voice.card == nil, "it no longer asks for something already allowed")
    #expect(!rig.scheduler.waiting.contains(VoiceController.noticeSeconds), "and its own timer is gone with it")
    rig.source.doubleTap()
    #expect(rig.model.voice?.phase == .listening && rig.listener.startCount == 1)
}

@Test @MainActor func aRetryThatSucceedsAfterTheNoticeWentLeavesTheBannerAlone() {
    let rig = Rig(enabled: true, granted: false)
    rig.trigger.start()
    rig.scheduler.advance(VoiceController.noticeSeconds)            // the notice went by itself
    #expect(rig.model.voice == nil)
    rig.voice.showNotice("Another thing to do.")                    // something else is showing now
    rig.permission.granted = true
    rig.scheduler.advance(VoiceTrigger.retrySeconds)
    #expect(rig.trigger.isWatching && rig.model.voice?.message == "Another thing to do.")
}

@Test @MainActor func islandBecomingActiveTriesAgainAtOnce() {
    let rig = Rig(enabled: true, granted: false)
    rig.trigger.start()
    #expect(rig.activations.subscribers == 1)
    rig.activations.fire()
    #expect(rig.source.startCalls == 2 && !rig.trigger.isWatching, "still not allowed: nothing else changes")
    #expect(rig.retryWaiting && rig.activations.subscribers == 1, "one timer and one subscription, not one more per try")
    rig.permission.granted = true
    rig.activations.fire()                                          // the person comes back from System Settings to Island
    #expect(rig.source.startCalls == 3 && rig.trigger.isWatching)
    #expect(!rig.retryWaiting && rig.activations.subscribers == 0)
}

@Test @MainActor func theRetryStopsWhenVoiceIsTurnedOff() async {
    let rig = Rig(enabled: true, granted: false)
    rig.trigger.start()
    #expect(rig.retryWaiting && rig.noticeShows)
    rig.settings.update { $0.voiceEnabled = false }
    #expect(await eventually { !rig.retryWaiting }, "no more tries once voice is off")
    #expect(rig.activations.subscribers == 0)
    #expect(rig.model.voice == nil, "and the notice goes with it")
    rig.permission.granted = true
    rig.scheduler.advance(120)
    rig.activations.fire()
    #expect(rig.source.startCalls == 1 && !rig.trigger.isWatching, "nothing starts while voice is off, even once allowed")
}

@Test @MainActor func theNoticeIsShownOncePerFailedStartNotOnEveryRetry() async {
    let rig = Rig(enabled: true, granted: false)
    rig.trigger.start()
    #expect(rig.model.voice == noticeCard)
    rig.scheduler.advance(VoiceController.noticeSeconds)
    #expect(rig.model.voice == nil, "the notice goes by itself")
    rig.scheduler.advance(VoiceTrigger.retrySeconds * 6)
    rig.activations.fire()
    #expect(rig.source.startCalls >= 8, "it kept trying (\(rig.source.startCalls))")
    #expect(rig.model.voice == nil, "but said it once: the banner does not come back with every try")

    // Off and on again, still not allowed: that is a new failed start, and it is said again.
    rig.settings.update { $0.voiceEnabled = false }
    #expect(await eventually { !rig.retryWaiting })
    rig.settings.update { $0.voiceEnabled = true }
    #expect(await eventually { rig.noticeShows })
    #expect(rig.model.voice == noticeCard)
}

// MARK: Quitting

@Test @MainActor func shutdownStopsTheMonitorAndForgetsTheSwitch() async {
    let rig = Rig(enabled: true)
    rig.trigger.start()
    #expect(rig.trigger.isWatching)
    rig.source.doubleTap()
    #expect(rig.listener.isRunning)
    // What IslandServices.willTerminate does.
    rig.trigger.shutdown()
    rig.voice.shutdown()
    #expect(!rig.trigger.isWatching && rig.source.stopCalls == 1 && !rig.source.isInstalled)
    #expect(!rig.listener.isRunning && rig.model.voice == nil)
    // The switch is no longer followed.
    rig.settings.update { $0.voiceEnabled = false }
    await letTheSwitchBeFollowed()
    rig.settings.update { $0.voiceEnabled = true }
    await letTheSwitchBeFollowed()
    #expect(rig.source.startCalls == 1 && rig.source.stopCalls == 1 && !rig.source.isInstalled)
}

@Test @MainActor func shutdownWhileWaitingForThePermissionStopsTrying() {
    let rig = Rig(enabled: true, granted: false)
    rig.trigger.start()
    #expect(rig.retryWaiting)
    rig.trigger.shutdown()
    #expect(!rig.retryWaiting && rig.activations.subscribers == 0)
    rig.permission.granted = true
    rig.scheduler.advance(120)
    #expect(rig.source.startCalls == 1 && !rig.trigger.isWatching)
}

@Test func islandServicesWiresTheTriggerTheSweepAndTheQuit() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let file = try String(contentsOf: root.appendingPathComponent("Sources/IslandUI/App/IslandServices.swift"), encoding: .utf8)
    func body(after marker: String) throws -> String {
        let start = try #require(file.range(of: marker), "\(marker) is in IslandServices")
        let end = file.range(of: "\n    }\n", range: start.upperBound..<file.endIndex)?.lowerBound ?? file.endIndex
        return String(file[start.upperBound..<end])
    }
    #expect(file.contains("ControlKeyMonitor(onDoubleTap:"), "the real monitor is the one the app uses")
    let start = try body(after: "public func start() {")
    #expect(start.contains("VoicePromptSweep.removeStale(in:"), "old prompt files are swept at launch")
    #expect(start.contains("voiceTrigger.start()"))
    let quit = try body(after: "public func willTerminate() {")
    #expect(quit.contains("voiceTrigger.shutdown()") && quit.contains("voice.shutdown()"), "quitting stops the monitor and the session")
}

// MARK: The notice itself

@Test @MainActor func aNoticeIsNotASessionAndGoesByItself() {
    let rig = Rig(enabled: true)
    rig.voice.showNotice("Something to do in System Settings.")
    #expect(rig.model.voice == VoiceCard(phase: .failed, transcript: "", steps: [], secondsLeft: nil, message: "Something to do in System Settings.",
                                         isNotice: true))
    #expect(!rig.voice.isBusy && rig.listener.startCount == 0)
    rig.scheduler.advance(VoiceController.resultSeconds)
    #expect(rig.model.voice != nil, "it stays longer than a result: it says what to do")
    rig.scheduler.advance(VoiceController.noticeSeconds - VoiceController.resultSeconds)
    #expect(rig.model.voice == nil)
    // A double tap during a notice starts listening.
    rig.voice.showNotice("Again.")
    rig.voice.doubleTapped()
    #expect(rig.model.voice?.phase == .listening && rig.listener.isRunning)
    rig.scheduler.advance(VoiceController.noticeSeconds)
    #expect(rig.model.voice?.phase == .listening, "the notice's timer does not end the session that replaced it")
}

@Test @MainActor func dismissNoticeTakesAwayOnlyThatNoticeAndItsTimer() {
    let rig = Rig(enabled: true)
    rig.voice.showNotice("Allow it.")
    rig.voice.dismissNotice("Something else.")
    #expect(rig.model.voice?.message == "Allow it.", "another notice's message takes nothing away")
    rig.voice.dismissNotice("Allow it.")
    #expect(rig.model.voice == nil && rig.voice.card == nil)
    #expect(rig.scheduler.waiting.isEmpty, "its dismiss timer is cancelled, not left to fire later")
    rig.voice.dismissNotice("Allow it.")                            // twice: nothing happens
    #expect(rig.model.voice == nil)
}

@Test @MainActor func dismissNoticeLeavesALiveSessionsCardAndItsTimersAlone() {
    let rig = Rig(enabled: true)
    // A notice, then a session that replaced it.
    rig.voice.showNotice("Allow it.")
    rig.voice.doubleTapped()
    #expect(rig.model.voice?.phase == .listening)
    rig.voice.dismissNotice("Allow it.")
    #expect(rig.model.voice?.phase == .listening && rig.listener.isRunning, "the session's card and microphone stay")
    // The session's own timers still belong to it (the generation did not move): its 60 s cap still ends it.
    rig.scheduler.advance(VoiceController.listeningCap)
    #expect(rig.model.voice == VoiceCard(phase: .failed, transcript: "", steps: [], secondsLeft: nil,
                                         message: VoiceFailure.nothingHeard.message))
    #expect(!rig.listener.isRunning)
}

@Test @MainActor func dismissNoticeLeavesADifferentFailedCardAlone() {
    let rig = Rig(enabled: true)
    rig.voice.doubleTapped()
    rig.scheduler.advance(VoiceController.listeningCap)             // nothing was heard: a failed command's card
    let failed = VoiceCard(phase: .failed, transcript: "", steps: [], secondsLeft: nil, message: VoiceFailure.nothingHeard.message)
    #expect(rig.model.voice == failed)
    rig.voice.dismissNotice(VoiceTrigger.inputMonitoringNotice)
    rig.voice.dismissNotice(VoiceFailure.nothingHeard.message)      // the same words, but it is not a notice
    #expect(rig.model.voice == failed, "a failed command's card is not a notice")
    rig.scheduler.advance(VoiceController.resultSeconds)
    #expect(rig.model.voice == nil, "and it still goes on its own timer")
}

@Test @MainActor func aNoticeNeverInterruptsASessionAndNothingShowsAfterQuitting() {
    let rig = Rig(enabled: true)
    rig.voice.doubleTapped()
    rig.voice.showNotice("Not now.")
    #expect(rig.model.voice?.phase == .listening && rig.listener.isRunning, "dropped while listening")
    rig.voice.shutdown()
    rig.voice.showNotice("Not after quitting.")
    #expect(rig.model.voice == nil)
}

// MARK: The notice in the island: information only

private let sampleAlert = EventAlert(eventID: "e", title: "Design review", start: Date(timeIntervalSinceReferenceDate: 800_000_600),
                                     colorHex: nil, meeting: nil)
private let sampleAgent = AgentCard(id: "a", kind: .permission, session: AgentSessionInfo(sessionID: "s", cwd: "/tmp/work"), label: "work",
                                    title: "t", detail: "d", options: [], answerable: false,
                                    createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000))
private let liveCard = VoiceCard(phase: .listening, transcript: "open", steps: [], secondsLeft: nil, message: nil)

@Test @MainActor func aNoticeDoesNotTakeThePointerOrHoldACalendarAlertButASessionDoes() {
    let rig = Rig(enabled: true)
    let model = rig.model
    let alertWaits = IslandServices.alertWaits(for: model)
    rig.voice.showNotice("Allow it.")
    #expect(model.voice?.isNotice == true && !model.voiceSessionShows)
    #expect(!IslandPanelController.bannerOwnsPointer(model), "hovering may open the island, and the panel takes the click")
    #expect(!alertWaits(), "a calendar alert does not wait for a notice")
    #expect(IslandPanelController.hoverMayOpen(hasAgentBanner: IslandPanelController.bannerOwnsPointer(model)))
    #expect(IslandPanelController.shouldInterceptMouse(mode: .collapsed, isFocusView: false,
                                                       hasAgentBanner: IslandPanelController.bannerOwnsPointer(model)))
    // A session's banner still owns the pointer and holds alerts.
    rig.voice.doubleTapped()
    #expect(model.voice?.phase == .listening && model.voiceSessionShows)
    #expect(IslandPanelController.bannerOwnsPointer(model) && alertWaits())
    rig.voice.cancel()
    #expect(!IslandPanelController.bannerOwnsPointer(model) && !alertWaits())
    // An agent's banner still makes the alert wait, notice or not.
    model.showAgentBanner(sampleAgent, more: 0)
    rig.voice.showNotice("Allow it.")
    #expect(alertWaits() && IslandPanelController.bannerOwnsPointer(model))
}

@Test @MainActor func aCalendarAlertOrAnAgentsBannerShowsOverANoticeAndTheFrameFollows() throws {
    let rig = Rig(enabled: true)
    let model = rig.model
    rig.voice.showNotice("Allow it.")
    let notice = try #require(model.voice)
    #expect(IslandBanner.shown(in: model) == .voice(notice))
    #expect(IslandPanelController.bannerSize(for: model) == NotchGeometry.voiceBannerSize(for: notice))
    model.showAlert(sampleAlert)
    #expect(IslandBanner.shown(in: model) == .alert(sampleAlert), "the alert comes first")
    #expect(IslandPanelController.bannerSize(for: model) == nil, "so the island is sized for the alert, not the notice")
    model.showAgentBanner(sampleAgent, more: 0)
    #expect(IslandBanner.shown(in: model) == .agent(sampleAgent))
    #expect(IslandPanelController.bannerSize(for: model) == NotchGeometry.agentBannerSize(for: sampleAgent))
    // A session's banner still comes before both.
    model.showVoice(liveCard)
    #expect(IslandBanner.shown(in: model) == .voice(liveCard))
    #expect(IslandPanelController.bannerSize(for: model) == NotchGeometry.voiceBannerSize(for: liveCard))
}

@Test @MainActor func aNoticeStaysBehindTheOpenIsland() {
    var notice = liveCard
    notice.phase = .failed
    notice.isNotice = true
    #expect(IslandBanner.overOpenIsland(.voice(notice)) == nil, "it would cover the open island's top")
    #expect(IslandBanner.overOpenIsland(.voice(liveCard)) == .voice(liveCard))
    #expect(IslandBanner.overOpenIsland(.alert(sampleAlert)) == .alert(sampleAlert))
    #expect(IslandBanner.overOpenIsland(.agent(sampleAgent)) == .agent(sampleAgent))
    #expect(IslandBanner.overOpenIsland(nil) == nil)
}

@Test func aClickOnTheClosedIslandsNoticePutsItAway() {
    #expect(IslandPanelController.clickAction(mode: .collapsed, hasAlert: false, hasAgentBanner: false, hasNotice: true) == .dismissNotice)
    #expect(IslandPanelController.clickAction(mode: .collapsed, hasAlert: true, hasAgentBanner: false, hasNotice: true) == .dismissAlert,
            "the alert is the one showing")
    #expect(IslandPanelController.clickAction(mode: .collapsed, hasAlert: false, hasAgentBanner: true, hasNotice: true) == .nothing)
    #expect(IslandPanelController.clickAction(mode: .expanded, hasAlert: false, hasAgentBanner: false, hasNotice: true) == .open)
    #expect(IslandPanelController.clickAction(mode: .collapsed, hasAlert: false, hasAgentBanner: false) == .open)
}

@Test func aClickOnAClosedNoticeDoesNotTakeTheKeyboard() {
    func takes(_ mode: IslandMode, focus: Bool = false, alert: Bool = false, agent: Bool = false, notice: Bool = false) -> Bool {
        IslandPanelController.clickTakesKeyboard(mode: mode, isFocusView: focus, hasAlert: alert, hasAgentBanner: agent,
                                                 hasNotice: notice)
    }
    // The regression: the click only puts the notice away, the island stays closed, so the keyboard must stay in the person's app.
    #expect(!takes(.collapsed, notice: true))
    // Everything else as before: a closed idle island (the click opens it) and the open island take it; a closed island's alert
    // or banner and focus mode do not.
    #expect(takes(.collapsed))
    #expect(takes(.expanded) && takes(.expanded, notice: true) && takes(.expanded, alert: true) && takes(.expanded, agent: true))
    #expect(!takes(.collapsed, alert: true) && !takes(.collapsed, agent: true))
    #expect(!takes(.collapsed, focus: true) && !takes(.expanded, focus: true))
    // The whole table: the old rule, with the notice added beside the alert.
    for mode in [IslandMode.collapsed, .expanded] {
        for focus in [false, true] {
            for alert in [false, true] {
                for agent in [false, true] {
                    for notice in [false, true] {
                        let expected = !focus && (mode == .expanded || (!alert && !agent && !notice))
                        #expect(takes(mode, focus: focus, alert: alert, agent: agent, notice: notice) == expected,
                                "\(mode) focus \(focus) alert \(alert) agent \(agent) notice \(notice)")
                    }
                }
            }
        }
    }
}

@Test @MainActor func aNoticeCardGivesThePanelTheInputsThatKeepTheKeyboardOut() {
    let rig = Rig(enabled: true)
    rig.voice.showNotice("Allow it.")
    let model = rig.model
    #expect(!IslandPanelController.clickTakesKeyboard(
        mode: .collapsed, isFocusView: false, hasAlert: model.alert != nil,
        hasAgentBanner: IslandPanelController.bannerOwnsPointer(model), hasNotice: model.voice?.isNotice == true))
    rig.voice.dismissNotice("Allow it.")
    #expect(IslandPanelController.clickTakesKeyboard(
        mode: .collapsed, isFocusView: false, hasAlert: model.alert != nil,
        hasAgentBanner: IslandPanelController.bannerOwnsPointer(model), hasNotice: model.voice?.isNotice == true),
        "with nothing showing, a click opens the island and takes the keyboard")
}

@Test func thePanelWiresTheNoticeClickAndHoldsAlertsOnlyForASession() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let panel = try String(contentsOf: root.appendingPathComponent("Sources/IslandUI/Shell/IslandPanelController.swift"), encoding: .utf8)
    #expect(panel.contains("case .dismissNotice: if let notice { self.services.voice.dismissNotice(notice) }"))
    #expect(panel.contains("let voiceShows = model.voiceSessionShows"), "the alert hold follows a session, not a notice")
    #expect(!panel.contains("model.voice != nil"), "nothing in the panel treats any voice card as a session")
    let clicked = try #require(panel.range(of: "private func clickedIsland(_ event: NSEvent) {"))
    let clickedBody = String(panel[clicked.upperBound...].prefix(400))
    #expect(clickedBody.contains("Self.clickTakesKeyboard(") && clickedBody.contains("hasNotice: model.voice?.isNotice == true"),
            "the click monitor decides with the same rule the tests check")
    let services = try String(contentsOf: root.appendingPathComponent("Sources/IslandUI/App/IslandServices.swift"), encoding: .utf8)
    #expect(services.contains("isAgentBannerShowing: IslandServices.alertWaits(for: model)"))
    let rootView = try String(contentsOf: root.appendingPathComponent("Sources/IslandUI/Shell/RootView.swift"), encoding: .utf8)
    #expect(rootView.contains("IslandBanner.overOpenIsland(IslandBanner.shown(in: model))"), "the open island leaves a notice behind")
}

// MARK: claude missing from iTerm's shell

@Test @MainActor func claudeMissingFromITermsShellIsReportedNotSentAndThePromptIsRemoved() async throws {
    // The real line, run by a real shell whose PATH has no `claude`.
    let rig = Rig(enabled: true, iterm: { root in ShellITerm(path: "/usr/bin:/bin", home: root) })
    let work = rig.root.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    rig.settings.update { $0.voiceFolder = work.path }
    await rig.sayAndSend("check my jira board and plan the day")
    let card = try #require(rig.model.voice)
    #expect(card.phase == .failed && card.message == VoiceController.notStartedMessage, "\(card)")
    #expect(card.steps.map(\.state) == [.done, .done, .failed], "heard, iTerm opened, Claude did not start")
    #expect(card.message?.contains("Sent to Claude") == false)
    #expect(rig.promptFiles.isEmpty, "the shell left the file, and the controller removed it")
}

@Test @MainActor func withClaudeOnITermsShellPathTheSameLineIsSent() async throws {
    // The same, with a stand-in `claude` that writes down what it got.
    let bin = FileManager.default.temporaryDirectory.appendingPathComponent("voice-wiring-bin-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: bin) }
    let got = bin.appendingPathComponent("got.txt")
    let stub = bin.appendingPathComponent("claude")
    try "#!/bin/sh\nprintf '%s' \"$1\" > '\(got.path)'\n".write(to: stub, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
    let rig = Rig(enabled: true, iterm: { root in ShellITerm(path: "\(bin.path):/usr/bin:/bin", home: root) })
    let work = rig.root.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    rig.settings.update { $0.voiceFolder = work.path }
    await rig.sayAndSend("check my jira board and plan the day")
    #expect(rig.model.voice?.phase == .done && rig.model.voice?.message?.hasPrefix("Sent to Claude in iTerm") == true,
            "\(String(describing: rig.model.voice))")
    #expect(try String(contentsOf: got, encoding: .utf8) == "check my jira board and plan the day")
    #expect(rig.promptFiles.isEmpty)
}

// MARK: The prompt folder's sweep

@Test func theSweepRemovesOnlyOldPlainFilesDirectlyInsideThePromptFolder() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("voice-sweep-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    let prompts = IslandServices.voicePromptDirectory(in: root)
    try fm.createDirectory(at: prompts, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let outside = root.appendingPathComponent("outside", isDirectory: true)
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)

    let now = Date()
    let old = now.addingTimeInterval(-(VoicePromptSweep.staleAfter + 60))
    let recent = now.addingTimeInterval(-10)
    func file(_ url: URL, modified: Date) throws {
        try Data("words".utf8).write(to: url)
        try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
    try file(prompts.appendingPathComponent("old-prompt"), modified: old)
    try file(prompts.appendingPathComponent("recent-prompt"), modified: recent)
    let sub = prompts.appendingPathComponent("folder", isDirectory: true)
    try fm.createDirectory(at: sub, withIntermediateDirectories: true)
    try file(sub.appendingPathComponent("old-inside-a-folder"), modified: old)
    try fm.setAttributes([.modificationDate: old], ofItemAtPath: sub.path)
    let target = outside.appendingPathComponent("old-outside")
    try file(target, modified: old)
    try fm.createSymbolicLink(at: prompts.appendingPathComponent("link"), withDestinationURL: target)
    // The link itself is old too (`lutimes` dates the link, not what it points to), so only its kind keeps it.
    var linkTimes = [timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0), timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0)]
    #expect(lutimes(prompts.appendingPathComponent("link").path, &linkTimes) == 0)

    let removed = VoicePromptSweep.removeStale(in: prompts, now: now)
    #expect(removed == ["old-prompt"], "\(removed)")
    #expect(!fm.fileExists(atPath: prompts.appendingPathComponent("old-prompt").path))
    #expect(fm.fileExists(atPath: prompts.appendingPathComponent("recent-prompt").path), "a prompt under a minute old may be in use")
    #expect(fm.fileExists(atPath: sub.appendingPathComponent("old-inside-a-folder").path), "nothing below the folder's own files")
    #expect(fm.fileExists(atPath: sub.path), "a folder is not a prompt file")
    #expect((try? fm.destinationOfSymbolicLink(atPath: prompts.appendingPathComponent("link").path)) != nil, "a link is left alone")
    #expect(fm.fileExists(atPath: target.path), "and what it points to, outside, is never touched")

    // A prompt folder that is itself a link is not followed: nothing in the folder it points to goes.
    let linked = root.appendingPathComponent("linked-prompts")
    try fm.createSymbolicLink(at: linked, withDestinationURL: outside)
    #expect(VoicePromptSweep.removeStale(in: linked, now: now).isEmpty)
    #expect(fm.fileExists(atPath: target.path))
    // No folder yet (voice never used): nothing to do, no folder made.
    let missing = root.appendingPathComponent("never-made", isDirectory: true)
    #expect(VoicePromptSweep.removeStale(in: missing, now: now).isEmpty)
    #expect(!fm.fileExists(atPath: missing.path))
}

// MARK: Settings

@Test @MainActor func chooseFolderWritesVoiceFolder() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-settings-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("settings.json")
    let settings = SettingsStore(store: FileStore(url: url, defaultValue: IslandCore.Settings()))
    #expect(VoiceSettingsSection.folderLabel(settings.settings.voiceFolder) == "None chosen")

    var startedAt: [URL?] = []
    VoiceSettingsSection.chooseFolder(settings: settings) { start in
        startedAt.append(start)
        return URL(fileURLWithPath: "/Users/someone/Projects/work", isDirectory: true)
    }
    #expect(settings.settings.voiceFolder == "/Users/someone/Projects/work")
    // Cancelled: the folder stays, and the chooser opened at the folder already chosen.
    VoiceSettingsSection.chooseFolder(settings: settings) { start in
        startedAt.append(start)
        return nil
    }
    #expect(settings.settings.voiceFolder == "/Users/someone/Projects/work")
    #expect(startedAt.count == 2 && startedAt[0] == nil && startedAt[1]?.path == "/Users/someone/Projects/work")
    // Saved: a fresh read of the file has it.
    let reread = SettingsStore(store: FileStore(url: url, defaultValue: IslandCore.Settings()))
    #expect(reread.settings.voiceFolder == "/Users/someone/Projects/work")
    #expect(VoiceSettingsSection.folderLabel("/Users/someone/Projects/work") == "/Users/someone/Projects/work")

    // The switch writes voiceEnabled.
    let toggle = VoiceSettingsSection.enabledBinding(settings)
    #expect(!toggle.wrappedValue)
    toggle.wrappedValue = true
    #expect(settings.settings.voiceEnabled && toggle.wrappedValue)
    toggle.wrappedValue = false
    #expect(!settings.settings.voiceEnabled)
}

@Test func settingsWindowHasTheVoiceAssistantSection() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let window = try String(contentsOf: root.appendingPathComponent("Sources/IslandUI/Settings/SettingsWindow.swift"), encoding: .utf8)
    #expect(window.contains("VoiceSettingsSection(settings: settings)"))
    let section = try String(contentsOf: root.appendingPathComponent("Sources/IslandUI/Voice/VoiceSettingsSection.swift"), encoding: .utf8)
    for text in ["Section(\"Voice assistant\")", "\"Double-tap Control to talk\"", "Folder for new Claude sessions", "Choose…",
                 "Microphone", "Speech Recognition", "Input Monitoring", "iTerm",
                 "canChooseDirectories = true", "canChooseFiles = false", "chooseFolder(settings: settings"] {
        #expect(section.contains(text), "the section has \(text)")
    }
}

// MARK: Packaging

@Test func theAppSaysWhyItNeedsTheMicrophoneSpeechAndITermAndMaySendAppleEvents() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func plist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], "\(path) is a plist")
    }
    let info = try plist("Packaging/Info.plist")
    for key in ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription", "NSAppleEventsUsageDescription"] {
        let text = info[key] as? String ?? ""
        #expect(text.hasPrefix("Island "), "\(key) is said in Island's plain words: \(text)")
        #expect(text.count > 40 && text.count < 300, "\(key): \(text)")
    }
    #expect((info["NSAppleEventsUsageDescription"] as? String)?.contains("iTerm") == true)
    #expect((info["NSMicrophoneUsageDescription"] as? String)?.contains("never keeps the sound") == true)

    let entitlements = try plist("Packaging/Island.entitlements")
    #expect(entitlements["com.apple.security.automation.apple-events"] as? Bool == true)
    #expect(entitlements["com.apple.security.device.audio-input"] as? Bool == true, "the microphone entitlement is still there")
}
