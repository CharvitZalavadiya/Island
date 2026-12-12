import AppKit
import Foundation
import Observation
import IslandCore

/// What the board puts on the screen. The real one is `WidgetWindowPresenter`; tests use a stand-in.
@MainActor
protocol WidgetPresenting: AnyObject {
    var isShowing: Bool { get }
    /// The board whose cards the window shows.
    func attach(_ board: WidgetBoardController)
    /// Puts the board up: over the Mac's lock screen, or (not on the lock screen) as an ordinary window above the other windows.
    /// Returns false when it could not be put where it was asked.
    func show(onLockScreen: Bool, position: WidgetPosition) -> Bool
    func move(to position: WidgetPosition)
    /// Takes the window away; everything it did is undone.
    func hide()
}

/// One card of the board, with what it shows now.
enum WidgetCard: Identifiable, Equatable {
    case nowPlaying(NowPlayingTrack)
    case keepAwake(AwakeInfo)
    case nextEvent(NextEvent)
    case focusTimer(FocusInfo)
    case tasks(TaskInfo)
    case systemStats(StatsInfo)

    struct NextEvent: Equatable {
        /// Nil when the person has not allowed titles on the lock screen.
        var title: String?
        var start: Date
        var isNow: Bool
    }

    struct AwakeInfo: Equatable {
        /// Seconds left; nil for a session that lasts until it is stopped.
        var remaining: TimeInterval?
        /// How much of a timed session is left, 1 down to 0.
        var fraction: Double?
    }

    struct FocusInfo: Equatable {
        var phase: PomodoroPhase
        var isPaused: Bool
        var isStopwatch: Bool
        var seconds: TimeInterval
    }

    struct TaskInfo: Equatable {
        var count: Int
        /// Every task that is left, in the list's order; empty when the person has not allowed titles on the lock screen.
        var titles: [String]
    }

    struct StatsInfo: Equatable {
        var cpu: Double
        var memory: Double
    }

    var kind: WidgetCardKind {
        switch self {
        case .nowPlaying: .nowPlaying
        case .keepAwake: .keepAwake
        case .nextEvent: .nextEvent
        case .focusTimer: .focusTimer
        case .tasks: .tasks
        case .systemStats: .systemStats
        }
    }

    var id: String { kind.rawValue }
}

/// The widget board: cards (what is playing, the next event, the Focus timer, tasks, the system) that Island puts over the Mac's lock
/// screen while it is locked, and takes away the moment it is unlocked. It is off until the person turns it on in the Tools tab, only
/// listens to what is playing while it is up, and shows only times and counts for what is private unless the person allows more.
///
/// HOW IT STAYS SAFE. The board is one small window that Island puts over the lock screen with private macOS calls; it never holds,
/// changes or unlocks anything. If those calls are missing (a newer macOS), nothing is shown and the settings say so. Quit Island and
/// it is gone. It cannot be used to unlock the Mac: it has no keyboard and the lock screen itself is untouched.
@Observable
@MainActor
final class WidgetBoardController {
    enum Presentation: Equatable {
        case none
        case lockScreen
        /// Shown on the desktop for a few seconds, to see how the board looks.
        case preview
    }

    enum LockResult: Equatable {
        /// The Mac has not been locked yet since Island started.
        case never
        /// The board was put over the lock screen (this says the calls worked, not that macOS drew it).
        case shown
        case unavailable
    }

    private(set) var presentation: Presentation = .none
    private(set) var lastLock: LockResult = .never
    /// The next event in the next day, for the Next event card.
    private(set) var upcoming: CalendarEvent?

    let nowPlaying: NowPlayingController
    let lyrics: LyricsService

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let pomodoro: PomodoroController
    @ObservationIgnored private let tasks: TasksController
    @ObservationIgnored private let stats: StatsSampler
    @ObservationIgnored private let keepAwake: KeepAwakeViewModel
    @ObservationIgnored private let calendar: CalendarEventSource
    @ObservationIgnored private let presenter: WidgetPresenting
    @ObservationIgnored private let observeLock: (@escaping @MainActor (Bool) -> Void) -> () -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var stopObserving: (() -> Void)?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTimer: Timer?
    @ObservationIgnored private var startedStats = false

    init(
        settings: SettingsStore, nowPlaying: NowPlayingController, pomodoro: PomodoroController, tasks: TasksController,
        stats: StatsSampler, keepAwake: KeepAwakeViewModel, calendar: CalendarEventSource, presenter: WidgetPresenting,
        lyrics: LyricsService? = nil,
        observeLock: @escaping (@escaping @MainActor (Bool) -> Void) -> () -> Void = WidgetBoardController.systemLockObserver,
        now: @escaping () -> Date = Date.init
    ) {
        self.settings = settings
        self.nowPlaying = nowPlaying
        self.pomodoro = pomodoro
        self.tasks = tasks
        self.stats = stats
        self.keepAwake = keepAwake
        self.calendar = calendar
        self.presenter = presenter
        self.lyrics = lyrics ?? LyricsService()
        self.observeLock = observeLock
        self.now = now
        presenter.attach(self)
    }

    /// The Mac telling that its screen was locked or unlocked.
    nonisolated static func systemLockObserver(_ handler: @escaping @MainActor (Bool) -> Void) -> () -> Void {
        let center = DistributedNotificationCenter.default()
        let locked = center.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler(true) }
        }
        let unlocked = center.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler(false) }
        }
        return {
            center.removeObserver(locked)
            center.removeObserver(unlocked)
        }
    }

    // MARK: Starting and stopping

    func start() {
        guard stopObserving == nil else { return }
        stopObserving = observeLock { [weak self] locked in
            guard let self else { return }
            if locked { screenLocked() } else { screenUnlocked() }
        }
    }

    /// Island is quitting: the board goes, so nothing is left over the lock screen.
    func shutdown() {
        stopObserving?()
        stopObserving = nil
        dismiss()
    }

    // MARK: What the settings say

    var isEnabled: Bool { settings.settings.widgetsEnabled }
    var order: [WidgetCardKind] { WidgetCards.order(from: settings.settings.widgetCardOrder) }
    var activeKinds: [WidgetCardKind] { settings.settings.widgetActiveCards }
    var position: WidgetPosition { settings.settings.widgetPositionChoice }
    var lyricsEnabled: Bool { settings.settings.widgetLyrics }
    var showsDetails: Bool { settings.settings.widgetShowDetails }
    func isOn(_ kind: WidgetCardKind) -> Bool { settings.settings.widgetCardsOn.contains(kind.rawValue) }

    func setEnabled(_ on: Bool) {
        settings.update { $0.widgetsEnabled = on }
        if !on, presentation == .lockScreen { dismiss() }
    }

    func setCard(_ kind: WidgetCardKind, on: Bool) {
        settings.update {
            $0.widgetCardsOn.removeAll { $0 == kind.rawValue }
            if on { $0.widgetCardsOn.append(kind.rawValue) }
        }
        sourcesChanged()
    }

    /// The cards in a new order (what dragging them in the settings makes).
    func setOrder(_ order: [WidgetCardKind]) {
        settings.update { $0.widgetCardOrder = order.map(\.rawValue) }
    }

    func setPosition(_ position: WidgetPosition) {
        settings.update { $0.widgetPosition = position.rawValue }
        if presentation != .none { presenter.move(to: position) }
    }

    func setLyrics(_ on: Bool) {
        settings.update { $0.widgetLyrics = on }
        updateLyrics()
    }

    func setShowsDetails(_ on: Bool) {
        settings.update { $0.widgetShowDetails = on }
    }

    // MARK: Lock and unlock

    private func screenLocked() {
        guard isEnabled else { return }
        present(onLockScreen: true)
    }

    private func screenUnlocked() { dismiss() }

    /// Shows the board on the desktop for a few seconds, so the person can see it without locking the Mac.
    func preview(seconds: TimeInterval = 10) {
        guard presentation != .lockScreen else { return }
        present(onLockScreen: false)
        guard presentation == .preview else { return }
        previewTask?.cancel()
        previewTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private func present(onLockScreen: Bool) {
        previewTask?.cancel()
        if presenter.isShowing { presenter.hide() }
        stopSources()
        let shown = presenter.show(onLockScreen: onLockScreen, position: position)
        if onLockScreen { lastLock = shown ? .shown : .unavailable }
        guard shown else {
            presentation = .none
            return
        }
        presentation = onLockScreen ? .lockScreen : .preview
        startSources()
    }

    func dismiss() {
        previewTask?.cancel()
        previewTask = nil
        stopSources()
        if presenter.isShowing { presenter.hide() }
        lyrics.reset()
        presentation = .none
    }

    // MARK: What the cards listen to (only while the board is up)

    private func startSources() {
        let kinds = Set(activeKinds)
        if kinds.contains(.nowPlaying) { nowPlaying.start(for: .widgets) }
        if kinds.contains(.systemStats), !stats.isRunning {
            stats.start()
            startedStats = true
        }
        if kinds.contains(.keepAwake) { keepAwake.refresh() }      // what the Mac is doing now, not what it was when last looked at
        if kinds.contains(.nextEvent) {
            refreshEvent()
            let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshEvent() }
            }
            RunLoop.main.add(timer, forMode: .common)
            refreshTimer = timer
        }
    }

    private func stopSources() {
        nowPlaying.stop(for: .widgets)
        if startedStats {
            stats.stop()
            startedStats = false
        }
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    /// A card was switched on or off while the board is up.
    private func sourcesChanged() {
        guard presentation != .none else { return }
        stopSources()
        startSources()
    }

    func refreshEvent() {
        guard calendar.authorization() == .authorized else {
            upcoming = nil
            return
        }
        let current = now()
        upcoming = calendar.events(from: current, to: current.addingTimeInterval(24 * 3600))
            .filter { !$0.isAllDay && $0.end > current }
            .min { $0.start < $1.start }
    }

    // MARK: The cards

    /// The cards that have something to show now, in the person's order.
    var cards: [WidgetCard] {
        activeKinds.compactMap { kind in
            switch kind {
            case .nowPlaying:
                return nowPlaying.track.map { .nowPlaying($0) }
            case .keepAwake:
                guard keepAwake.status != .off else { return nil }
                return .keepAwake(.init(remaining: keepAwake.remaining, fraction: keepAwake.progress))
            case .nextEvent:
                guard let event = upcoming else { return nil }
                return .nextEvent(.init(title: showsDetails ? event.title : nil, start: event.start, isNow: event.start <= now()))
            case .focusTimer:
                let snapshot = pomodoro.snapshot
                guard snapshot.status != .idle else { return nil }
                let stopwatch = snapshot.mode == .stopwatch
                return .focusTimer(.init(
                    phase: snapshot.phase, isPaused: snapshot.status == .paused, isStopwatch: stopwatch,
                    seconds: stopwatch ? snapshot.elapsed : snapshot.remaining))
            case .tasks:
                let open = tasks.items.filter { !$0.isCompleted }
                guard !open.isEmpty else { return nil }
                return .tasks(.init(count: open.count, titles: showsDetails ? open.map(\.title) : []))
            case .systemStats:
                let memory = stats.memoryTotalBytes > 0 ? Double(stats.memoryUsedBytes) / Double(stats.memoryTotalBytes) : 0
                return .systemStats(.init(cpu: stats.cpuPercent / 100, memory: memory))
            }
        }
    }

    /// The Keep awake card's button: the Mac may sleep again.
    func stopKeepingAwake() { keepAwake.stop() }

    // MARK: Lyrics

    /// What the lyrics card needs: the lyrics of the song playing, when they were found and are switched on.
    var foundLyrics: Lyrics? {
        guard lyricsEnabled, case .found(let lyrics) = lyrics.state else { return nil }
        return lyrics
    }

    /// Changes when the song or the switch changes, so the board looks the lyrics up again.
    var lyricsKey: String {
        guard lyricsEnabled, let track = nowPlaying.track else { return "" }
        return "\(track.title)|\(track.artist ?? "")|\(track.album ?? "")|\(Int((track.duration ?? 0).rounded()))"
    }

    /// Asks for the lyrics of what is playing (only while the board is up and lyrics are on).
    func updateLyrics() {
        let track = presentation == .none || !activeKinds.contains(.nowPlaying) ? nil : nowPlaying.track
        lyrics.update(for: track, enabled: lyricsEnabled)
    }
}
