import Foundation
import AppKit
import Testing
import IslandCore
@testable import IslandUI

// The widget board: when it goes up and comes down, what each card shows (and hides), and the lyrics lookup. No real window, lock
// screen, player or network: made-up ones stand in.

@MainActor private final class FakeReporting: NowPlayingReporting {
    private(set) var stopped = false
    func stop() { stopped = true }
}

@MainActor private final class FakeBackend: NowPlayingBackend {
    private(set) var reporting: [FakeReporting] = []
    private var onReading: (@Sendable (NowPlayingReading) -> Void)?
    func startReporting(
        onReading: @escaping @Sendable (NowPlayingReading) -> Void, onEnd: @escaping @Sendable () -> Void
    ) -> Result<NowPlayingReporting, NowPlayingBackendError> {
        self.onReading = onReading
        let handle = FakeReporting()
        reporting.append(handle)
        return .success(handle)
    }
    func send(_ command: NowPlayingCommand) {}
    func seek(to seconds: TimeInterval) {}
    func report(_ reading: NowPlayingReading) { onReading?(reading) }
    var running: Int { reporting.filter { !$0.stopped }.count }
}

@MainActor private final class FakePresenter: WidgetPresenting {
    var canShowOnLock = true
    private(set) var shown: [(onLock: Bool, position: WidgetPosition)] = []
    private(set) var moves: [WidgetPosition] = []
    private(set) var hides = 0
    private(set) var isShowing = false
    func attach(_ board: WidgetBoardController) {}
    func show(onLockScreen: Bool, position: WidgetPosition) -> Bool {
        if onLockScreen, !canShowOnLock { return false }
        shown.append((onLockScreen, position))
        isShowing = true
        return true
    }
    func move(to position: WidgetPosition) { moves.append(position) }
    func hide() {
        hides += 1
        isShowing = false
    }
}

private final class FakeLyricsFetcher: LyricsFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    private var answer: Result<LyricsLookup, Error> = .success(.notFound)
    var requests: [String] { lock.withLock { asked } }
    func set(_ answer: Result<LyricsLookup, Error>) { lock.withLock { self.answer = answer } }
    func lookup(title: String, artist: String, album: String?, duration: TimeInterval?) async throws -> LyricsLookup {
        let result = lock.withLock { () -> Result<LyricsLookup, Error> in
            asked.append("\(title)|\(artist)")
            return answer
        }
        return try result.get()
    }
}

/// Waits for something that happens on its own a moment later. It counts tries instead of watching the clock: when other tests keep
/// the main thread busy for many seconds, a wait measured in time runs out before what it waits for has had a turn to run.
@MainActor private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<2000 {
        if condition() { return }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
}

/// A pretend Mac for Keep awake: remembers whether sleep is disabled; never touches the real power settings.
private final class AwakeMac: CommandRunner {
    var sleepDisabled = false
    func run(_ executable: String, _ args: [String]) throws -> CommandResult {
        let call = args.joined(separator: " ")
        if executable == "/usr/bin/pmset", args == ["-g"] {
            return CommandResult(status: 0, stdout: "Currently in use:\n SleepDisabled\t\t\(sleepDisabled ? 1 : 0)\n", stderr: "")
        }
        if call.hasSuffix("disablesleep 1") { sleepDisabled = true }
        if call.hasSuffix("disablesleep 0") { sleepDisabled = false }
        return CommandResult(status: 0, stdout: "", stderr: "")
    }
}

private final class NoInstaller: PermissionInstalling {
    func install() async throws {}
    func remove() async throws {}
}

private let now0 = Date(timeIntervalSince1970: 1_700_000_000)
private let song = NowPlayingTrack(title: "Song", artist: "Band", album: "Record", duration: 200, elapsed: 30, timestamp: now0, rate: 1, isPlaying: true)
private let synced = Lyrics(lines: [LyricLine(time: 1, text: "One"), LyricLine(time: 5, text: "Two")], isSynced: true)

/// What the board registered for lock events, and whether it took it away again.
@MainActor private final class LockHooks {
    var handler: (@MainActor (Bool) -> Void)?
    var removed = false
}

@MainActor private final class Rig {
    let board: WidgetBoardController
    let settings: SettingsStore
    let presenter = FakePresenter()
    let backend = FakeBackend()
    let nowPlaying: NowPlayingController
    let pomodoro: PomodoroController
    let tasks: TasksController
    let stats = StatsSampler()
    let mac = AwakeMac()
    let awake: KeepAwakeViewModel
    let calendar = FakeCalendarSource()
    let fetcher = FakeLyricsFetcher()
    let lyrics: LyricsService
    private let hooks = LockHooks()
    var observerRemoved: Bool { hooks.removed }

    init(enabled: Bool = true, cards: [WidgetCardKind] = [.nowPlaying], start: Bool = true) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widgets-\(UUID())", isDirectory: true)
        settings = SettingsStore(store: FileStore(url: folder.appendingPathComponent("settings.json"), defaultValue: IslandCore.Settings()))
        settings.update {
            $0.widgetsEnabled = enabled
            $0.widgetCardsOn = cards.map(\.rawValue)
        }
        nowPlaying = NowPlayingController(backend: backend, now: { now0 })
        pomodoro = PomodoroController(model: IslandModel(settings: settings), playSound: {})
        tasks = TasksController(store: TaskStore(store: FileStore(url: folder.appendingPathComponent("tasks.json"), defaultValue: [])))
        lyrics = LyricsService(fetcher: fetcher)
        let store = FileStore<KeepAwakeState?>(url: folder.appendingPathComponent("keep-awake.json"), defaultValue: nil)
        awake = KeepAwakeViewModel(
            model: IslandModel(settings: settings), controller: KeepAwakeController(runner: mac, stateStore: store, now: { now0 }),
            installer: NoInstaller(), now: { now0 })
        let hooks = self.hooks
        board = WidgetBoardController(
            settings: settings, nowPlaying: nowPlaying, pomodoro: pomodoro, tasks: tasks, stats: stats, keepAwake: awake, calendar: calendar,
            presenter: presenter, lyrics: lyrics,
            observeLock: { register in
                hooks.handler = register
                return { hooks.removed = true }
            },
            now: { now0 })
        if start { board.start() }
    }

    func lock() { hooks.handler?(true) }
    func unlock() { hooks.handler?(false) }
    func play() async {
        backend.report(.track(song))
        await eventually { nowPlaying.track != nil }
    }
}

private func event(_ title: String, start: TimeInterval, length: TimeInterval = 1800, allDay: Bool = false) -> CalendarEvent {
    CalendarEvent(id: title, title: title, start: now0.addingTimeInterval(start), end: now0.addingTimeInterval(start + length),
                  isAllDay: allDay, colorHex: nil, calendarTitle: "Work")
}

// MARK: When it goes up and comes down

@Test @MainActor func nothingIsShownWhileTheBoardIsOff() {
    let rig = Rig(enabled: false)
    rig.lock()
    #expect(rig.presenter.shown.isEmpty && rig.board.presentation == .none && rig.board.lastLock == .never)
}

@Test @MainActor func lockingPutsTheBoardOverTheLockScreenAndUnlockingTakesItAway() async {
    let rig = Rig()
    rig.lock()
    #expect(rig.presenter.shown.count == 1 && rig.presenter.shown[0].onLock && rig.presenter.shown[0].position == .bottomCenter)
    #expect(rig.board.presentation == .lockScreen && rig.board.lastLock == .shown)
    #expect(rig.backend.running == 1, "what is playing is listened to while the board is up")
    rig.unlock()
    #expect(rig.board.presentation == .none && !rig.presenter.isShowing)
    #expect(rig.backend.running == 0, "and not once it is down")
}

@Test @MainActor func ifMacOSWillNotLetItDrawOverTheLockScreenNothingIsShownAndTheSettingsCanSay() {
    let rig = Rig()
    rig.presenter.canShowOnLock = false
    rig.lock()
    #expect(rig.board.presentation == .none && rig.board.lastLock == .unavailable)
    #expect(rig.backend.running == 0 && !rig.presenter.isShowing, "nothing is started for a board that is not there")
}

@Test @MainActor func lockingTwiceKeepsOneBoardAndSwitchingOffWhileLockedTakesItAway() {
    let rig = Rig()
    rig.lock()
    rig.lock()
    #expect(rig.presenter.isShowing && rig.presenter.hides == 1, "the first window was taken away before the second went up")
    rig.board.setEnabled(false)
    #expect(rig.board.presentation == .none && !rig.presenter.isShowing && !rig.board.isEnabled)
}

@Test @MainActor func shuttingDownRemovesTheBoardAndStopsListeningForLocks() {
    let rig = Rig()
    rig.lock()
    rig.board.shutdown()
    #expect(!rig.presenter.isShowing && rig.observerRemoved && rig.backend.running == 0)
}

@Test @MainActor func aPreviewShowsOnTheDesktopAndGoesAwayByItself() async {
    let rig = Rig()
    rig.board.preview(seconds: 0.15)
    #expect(rig.presenter.shown.count == 1 && !rig.presenter.shown[0].onLock && rig.board.presentation == .preview)
    #expect(rig.board.lastLock == .never, "a preview says nothing about the lock screen")
    await eventually { rig.board.presentation == .none }
    #expect(rig.board.presentation == .none && !rig.presenter.isShowing && rig.backend.running == 0)
}

@Test @MainActor func aPreviewDoesNotCoverTheRealBoardAndLockingDuringOneSwitchesToIt() {
    let locked = Rig()
    locked.lock()
    locked.board.preview()
    #expect(locked.presenter.shown.count == 1 && locked.board.presentation == .lockScreen)

    let previewing = Rig()
    previewing.board.preview(seconds: 60)
    previewing.lock()
    #expect(previewing.board.presentation == .lockScreen && previewing.presenter.shown.last?.onLock == true)
    previewing.unlock()
    #expect(previewing.board.presentation == .none)
}

@Test @MainActor func aPreviewWorksEvenWhileTheBoardIsOff() {
    let rig = Rig(enabled: false)
    rig.board.preview(seconds: 60)
    #expect(rig.board.presentation == .preview)
    rig.board.dismiss()
}

// MARK: The cards

@Test @MainActor func theNowPlayingCardAppearsWhenSomethingPlaysAndNotBefore() async {
    let rig = Rig()
    rig.lock()
    #expect(rig.board.cards.isEmpty)
    await rig.play()
    #expect(rig.board.cards == [.nowPlaying(song)])
}

@Test @MainActor func theEventCardHidesTheTitleUnlessThePersonAllowsIt() {
    let rig = Rig(cards: [.nextEvent])
    rig.calendar.events = [event("Salary talk", start: 600), event("Lunch", start: 7200), event("Holiday", start: 0, allDay: true)]
    rig.lock()
    guard case .nextEvent(let hidden)? = rig.board.cards.first else { Issue.record("no event card"); return }
    #expect(hidden.title == nil && hidden.start == now0.addingTimeInterval(600) && !hidden.isNow, "the next event, not the all-day one, without its name")
    rig.board.setShowsDetails(true)
    guard case .nextEvent(let shown)? = rig.board.cards.first else { Issue.record("no event card"); return }
    #expect(shown.title == "Salary talk")
}

@Test @MainActor func anEventThatIsOnIsMarkedNowAndOneThatEndedIsSkipped() {
    let rig = Rig(cards: [.nextEvent])
    rig.board.setShowsDetails(true)
    rig.calendar.events = [event("Finished", start: -7200, length: 1800), event("On now", start: -300, length: 1800)]
    rig.lock()
    guard case .nextEvent(let info)? = rig.board.cards.first else { Issue.record("no event card"); return }
    #expect(info.title == "On now" && info.isNow)
}

@Test @MainActor func noCalendarAccessMeansNoEventCard() {
    let rig = Rig(cards: [.nextEvent])
    rig.calendar.access = .denied
    rig.calendar.events = [event("Meeting", start: 600)]
    rig.lock()
    #expect(rig.board.cards.isEmpty)
}

@Test @MainActor func theTasksCardCountsWhatIsLeftAndShowsTitlesOnlyWhenAllowed() {
    let rig = Rig(cards: [.tasks])
    rig.lock()
    #expect(rig.board.cards.isEmpty, "no tasks, no card")
    for title in ["One", "Two", "Three", "Four"] { rig.tasks.add(title: title, due: nil) }
    #expect(rig.board.cards == [.tasks(.init(count: 4, titles: []))])
    rig.board.setShowsDetails(true)
    #expect(rig.board.cards == [.tasks(.init(count: 4, titles: ["One", "Two", "Three", "Four"]))])
}

@Test @MainActor func theTasksCardListsEveryTaskThatIsLeftAndNoneThatAreDone() {
    let rig = Rig(cards: [.tasks])
    rig.board.setShowsDetails(true)
    for n in 1...12 { rig.tasks.add(title: "Task \(n)", due: nil) }
    rig.lock()
    guard case .tasks(let info)? = rig.board.cards.first else { Issue.record("no tasks card"); return }
    #expect(info.count == 12 && info.titles == (1...12).map { "Task \($0)" })
    if let done = rig.tasks.items.first(where: { $0.title == "Task 3" }) { rig.tasks.toggle(done) }
    guard case .tasks(let after)? = rig.board.cards.first else { Issue.record("no tasks card"); return }
    #expect(after.count == 11 && !after.titles.contains("Task 3") && after.titles.count == 11)
}

@Test @MainActor func theTimerCardShowsOnlyWhileTheTimerRunsOrIsPaused() {
    let rig = Rig(cards: [.focusTimer])
    rig.lock()
    #expect(rig.board.cards.isEmpty)
    rig.pomodoro.start()
    guard case .focusTimer(let running)? = rig.board.cards.first else { Issue.record("no timer card"); return }
    #expect(running.phase == .focus && !running.isPaused && running.seconds > 0)
    rig.pomodoro.pause()
    guard case .focusTimer(let paused)? = rig.board.cards.first else { Issue.record("no timer card"); return }
    #expect(paused.isPaused)
    rig.pomodoro.reset()
    #expect(rig.board.cards.isEmpty)
}

@Test @MainActor func theSystemCardSamplesOnlyWhileTheBoardIsUpAndLeavesARunningSamplerAlone() {
    let rig = Rig(cards: [.systemStats])
    #expect(!rig.stats.isRunning)
    rig.lock()
    #expect(rig.stats.isRunning && rig.board.cards.count == 1)
    rig.unlock()
    #expect(!rig.stats.isRunning, "it started the sampler, so it stops it")

    let busy = Rig(cards: [.systemStats])
    busy.stats.start()
    busy.lock()
    busy.unlock()
    #expect(busy.stats.isRunning, "the Stats tab was using it: left running")
    busy.stats.stop()
}

@Test @MainActor func cardsFollowTheSavedOrderAndSwitchingOneOnWhileUpStartsWhatItNeeds() async {
    let rig = Rig(cards: [.nowPlaying, .tasks])
    rig.tasks.add(title: "Task", due: nil)
    rig.board.setOrder([.tasks] + rig.board.order.filter { $0 != .tasks })      // dragged to the front
    rig.lock()
    await rig.play()
    #expect(rig.board.cards.map(\.kind) == [.tasks, .nowPlaying])
    rig.board.setCard(.systemStats, on: true)
    #expect(rig.stats.isRunning && rig.board.cards.map(\.kind) == [.tasks, .nowPlaying, .systemStats])
    rig.board.setCard(.systemStats, on: false)
    #expect(!rig.stats.isRunning)
    rig.unlock()
}

@Test @MainActor func movingTheBoardMovesTheWindowOnlyWhileItIsUp() {
    let rig = Rig()
    rig.board.setPosition(.bottomLeft)
    #expect(rig.presenter.moves.isEmpty && rig.board.position == .bottomLeft)
    rig.lock()
    #expect(rig.presenter.shown.last?.position == .bottomLeft)
    rig.board.setPosition(.bottomRight)
    #expect(rig.presenter.moves == [.bottomRight])
}

// MARK: Lyrics

@Test @MainActor func lyricsAreLookedUpOnlyWhenSwitchedOnAndAreRememberedForTheNextTime() async {
    let rig = Rig()
    rig.fetcher.set(.success(.found(synced)))
    rig.lyrics.update(for: song, enabled: false)
    #expect(rig.lyrics.state == .idle && rig.fetcher.requests.isEmpty, "off: nothing is asked")
    rig.lyrics.update(for: song, enabled: true)
    #expect(rig.lyrics.state == .loading)
    await eventually { rig.lyrics.state != .loading }
    #expect(rig.lyrics.state == .found(synced) && rig.fetcher.requests == ["Song|Band"])
    rig.lyrics.update(for: song, enabled: true)
    #expect(rig.fetcher.requests.count == 1, "the same song is not asked about twice")
    rig.lyrics.reset()
    rig.lyrics.update(for: song, enabled: true)
    #expect(rig.lyrics.state == .found(synced) && rig.fetcher.requests.count == 1, "and a song that comes round again is remembered")
}

@Test @MainActor func aSongWithNoArtistOrNothingPlayingIsNeverLookedUp() async {
    let rig = Rig()
    var anonymous = song
    anonymous.artist = nil
    rig.lyrics.update(for: anonymous, enabled: true)
    rig.lyrics.update(for: nil, enabled: true)
    #expect(rig.lyrics.state == .idle && rig.fetcher.requests.isEmpty)
}

@Test @MainActor func lyricsNotFoundInstrumentalAndFailedAreEachTold() async {
    let rig = Rig()
    rig.fetcher.set(.success(.notFound))
    rig.lyrics.update(for: song, enabled: true)
    await eventually { rig.lyrics.state != .loading }
    #expect(rig.lyrics.state == .notFound)

    var other = song
    other.title = "Tune"
    rig.fetcher.set(.success(.instrumental))
    rig.lyrics.update(for: other, enabled: true)
    await eventually { rig.lyrics.state != .loading }
    #expect(rig.lyrics.state == .instrumental)

    var third = song
    third.title = "Third"
    rig.fetcher.set(.failure(LyricsError.unavailable))
    rig.lyrics.update(for: third, enabled: true)
    await eventually { rig.lyrics.state != .loading }
    #expect(rig.lyrics.state == .failed)
    rig.fetcher.set(.success(.found(synced)))
    rig.lyrics.update(for: third, enabled: true)                       // a failure is not remembered: it asks again
    await eventually { rig.lyrics.state != .loading }
    #expect(rig.lyrics.state == .found(synced))
}

@Test @MainActor func aSlowAnswerForTheSongBeforeIsIgnored() async {
    let rig = Rig()
    rig.fetcher.set(.success(.found(synced)))
    rig.lyrics.update(for: song, enabled: true)
    var next = song
    next.title = "Next"
    rig.fetcher.set(.success(.instrumental))
    rig.lyrics.update(for: next, enabled: true)
    await eventually { rig.lyrics.state != .loading }
    #expect(rig.lyrics.state == .instrumental, "what the first song's lookup said does not replace the second's")
}

@Test @MainActor func theLyricsButtonNeedsLyricsSwitchedOnAndFoundAndTheBoardUp() async {
    let rig = Rig()
    rig.fetcher.set(.success(.found(synced)))
    rig.lock()
    await rig.play()
    rig.board.updateLyrics()
    #expect(rig.board.foundLyrics == nil && rig.fetcher.requests.isEmpty, "lyrics are off")
    rig.board.setLyrics(true)
    await eventually { rig.board.foundLyrics != nil }
    #expect(rig.board.foundLyrics == synced && rig.board.lyricsKey.hasPrefix("Song|Band"))
    rig.board.setLyrics(false)
    #expect(rig.board.foundLyrics == nil && rig.board.lyricsKey.isEmpty)
    rig.board.setLyrics(true)
    await eventually { rig.board.foundLyrics != nil }
    rig.unlock()
    #expect(rig.lyrics.state == .idle, "nothing is kept up once the board is down")
}

// MARK: The real window

/// The real window with real cards in it: it must have the size of its cards (a window of no size shows nothing, on the lock screen
/// or anywhere), sit on the screen along its bottom edge, really draw, follow the cards when they change, and go away cleanly.
@Test @MainActor func theRealWindowHasTheSizeOfItsCardsIsOnTheScreenAndReallyDraws() async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widgets-window-\(UUID())", isDirectory: true)
    let settings = SettingsStore(store: FileStore(url: folder.appendingPathComponent("settings.json"), defaultValue: IslandCore.Settings()))
    settings.update {
        $0.widgetsEnabled = true
        $0.widgetCardsOn = [WidgetCardKind.systemStats.rawValue]
    }
    let tasks = TasksController(store: TaskStore(store: FileStore(url: folder.appendingPathComponent("tasks.json"), defaultValue: [])))
    let presenter = WidgetWindowPresenter()
    let board = WidgetBoardController(
        settings: settings, nowPlaying: NowPlayingController(backend: FakeBackend()),
        pomodoro: PomodoroController(model: IslandModel(settings: settings), playSound: {}), tasks: tasks, stats: StatsSampler(),
        keepAwake: KeepAwakeViewModel(
            model: IslandModel(settings: settings),
            controller: KeepAwakeController(runner: AwakeMac(), stateStore: FileStore<KeepAwakeState?>(url: folder.appendingPathComponent("ka.json"), defaultValue: nil)),
            installer: NoInstaller()),
        calendar: FakeCalendarSource(), presenter: presenter)
    defer { presenter.shutdown() }

    board.preview(seconds: 60)
    #expect(board.presentation == .preview && presenter.isShowing)
    func panel() -> WidgetPanel? { NSApp.windows.compactMap { $0 as? WidgetPanel }.first }
    let first = try #require(panel())
    let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
    #expect(first.frame.width >= 320 && first.frame.height > 40, "a window with no size shows nothing: \(first.frame)")
    #expect(first.frame.minY == screen.frame.minY + 56 && first.frame.midX == screen.frame.midX && screen.frame.contains(first.frame))
    #expect(first.isVisible && !first.canBecomeKey, "it is up, and never takes the keyboard")

    let view = try #require(first.contentView)
    view.layoutSubtreeIfNeeded()
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    var drawn = 0
    for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 3) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 { drawn += 1 }
    }
    #expect(drawn > 200, "the card is really drawn (\(drawn) samples)")

    // A card comes: the window grows to fit it, and keeps its place along the bottom.
    let before = first.frame.height
    tasks.add(title: "A task", due: nil)
    board.setCard(.tasks, on: true)
    await eventually { (panel()?.frame.height ?? 0) > before + 20 }
    let grown = try #require(panel())
    #expect(grown.frame.height > before + 20 && grown.frame.minY == screen.frame.minY + 56, "grew from \(before) to \(grown.frame.height)")

    // Every pending task is listed, and a very long list does not push the board off the screen.
    let beforeTitles = try #require(panel()).frame.height
    board.setShowsDetails(true)
    for n in 1...80 { tasks.add(title: "Task \(n)", due: nil) }
    await eventually { (panel()?.frame.height ?? 0) > beforeTitles + 100 && panel()?.frame.minY == screen.frame.minY + 56 }
    let tall = try #require(panel()).frame
    #expect(tall.height > beforeTitles + 100, "the titles are listed: \(beforeTitles) -> \(tall.height)")
    #expect(screen.frame.contains(tall), "even 80 tasks fit on the screen: \(tall) in \(screen.frame)")
    #expect(tall.height < screen.frame.height * 0.85)

    for place in WidgetPosition.allCases {
        board.setPosition(place)
        let frame = try #require(panel()).frame
        #expect(screen.frame.contains(frame), "\(place): \(frame) is on the screen")
        switch place.column {
        case 0: #expect(frame.minX == screen.frame.minX + 28, "\(place)")
        case 1: #expect(abs(frame.midX - screen.frame.midX) <= 1, "\(place)")
        default: #expect(frame.maxX == screen.frame.maxX - 28, "\(place)")
        }
        switch place.row {
        case 0: #expect(frame.maxY == screen.frame.maxY - 64, "\(place)")
        case 1: #expect(abs(frame.midY - screen.frame.midY) <= 1, "\(place): the window is placed on whole pixels")
        default: #expect(frame.minY == screen.frame.minY + 56, "\(place)")
        }
    }
    board.dismiss()
    #expect(!presenter.isShowing && NSApp.windows.compactMap { $0 as? WidgetPanel }.allSatisfy { !$0.isVisible }, "nothing is left on the screen")
}


// MARK: Keep awake, and putting the cards in order

@Test @MainActor func theKeepAwakeCardShowsOnlyWhileTheMacIsKeptAwakeAndItsButtonLetsItSleep() {
    let rig = Rig(cards: [.keepAwake])
    rig.lock()
    #expect(rig.board.cards.isEmpty, "not kept awake: no card")
    rig.awake.minutes = 30
    rig.awake.start()
    guard case .keepAwake(let timed)? = rig.board.cards.first else { Issue.record("no keep awake card"); return }
    #expect(timed.remaining == 1800 && timed.fraction == 1)
    rig.board.stopKeepingAwake()
    #expect(rig.board.cards.isEmpty && rig.awake.status == .off && !rig.mac.sleepDisabled)

    rig.awake.isInfinite = true
    rig.awake.start()
    guard case .keepAwake(let endless)? = rig.board.cards.first else { Issue.record("no keep awake card"); return }
    #expect(endless.remaining == nil, "until it is turned off")
}

@Test @MainActor func lockingLooksAtWhatTheMacIsDoingNowSoAnOutsideChangeIsSeen() {
    let rig = Rig(cards: [.keepAwake])
    rig.mac.sleepDisabled = true                               // kept awake by something else since Island last looked
    #expect(rig.board.cards.isEmpty)
    rig.lock()
    #expect(rig.board.cards.count == 1)
}

@Test @MainActor func draggingCardsIntoANewOrderIsSavedAndFollowed() {
    let rig = Rig(cards: [.nowPlaying, .keepAwake, .tasks])
    rig.tasks.add(title: "T", due: nil)
    rig.mac.sleepDisabled = true
    rig.lock()
    rig.awake.refresh()
    #expect(rig.board.cards.map(\.kind) == [.keepAwake, .tasks], "the usual order (nothing is playing)")
    rig.board.setOrder([.tasks, .keepAwake, .nowPlaying])
    #expect(rig.board.cards.map(\.kind) == [.tasks, .keepAwake])
    #expect(rig.board.order == [.tasks, .keepAwake, .nowPlaying, .focusTimer, .nextEvent, .systemStats], "what was not placed follows")
    rig.unlock()
}

@Test @MainActor func theBoardStartsOnWithTheDefaultCards() {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widgets-defaults-\(UUID())", isDirectory: true)
    let fresh = SettingsStore(store: FileStore(url: folder.appendingPathComponent("settings.json"), defaultValue: IslandCore.Settings()))
    #expect(fresh.settings.widgetsEnabled)
    #expect(fresh.settings.widgetActiveCards == [.nowPlaying, .keepAwake, .focusTimer])
}
