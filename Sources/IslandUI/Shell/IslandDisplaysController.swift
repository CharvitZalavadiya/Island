import AppKit
import IslandCore

/// One display's island, as the coordinator sees it.
@MainActor
protocol DisplayIsland: AnyObject {
    func show()
    /// Puts the island back in place and on screen (a display woke up, or its arrangement changed).
    func refresh()
    func shutdown()
    var isOpen: Bool { get }
}

extension IslandPanelController: DisplayIsland {}

/// Keeps one island per display: each connected display has its own panel at its top center, with its own open or closed state, pin,
/// Max and focus mode (its own `IslandModel`, see `makeDisplayModel`), while what is shown (the live activities, banners, the tab)
/// is shared. A display that is connected gets its island, a display that goes away loses it, and the "Show on every display"
/// setting limits it to the home display.
@MainActor
final class IslandDisplaysController {
    private let model: IslandModel
    private let connectedDisplays: @MainActor () -> [IslandDisplay]
    private let makeIsland: (UInt32, IslandModel) -> DisplayIsland
    private(set) var islands: [UInt32: DisplayIsland] = [:]
    private var models: [UInt32: IslandModel] = [:]
    private var screenObserver: Any?
    private var wakeObserver: Any?
    private var isObserving = false

    init(
        model: IslandModel,
        displays: @escaping @MainActor () -> [IslandDisplay] = IslandDisplaysController.systemDisplays,
        makeIsland: @escaping (UInt32, IslandModel) -> DisplayIsland
    ) {
        self.model = model
        self.connectedDisplays = displays
        self.makeIsland = makeIsland
    }

    /// The number an island gets when the system gives no number for any screen: it is then drawn on the main screen.
    static let fallbackID: UInt32 = 0

    /// The displays the Mac has now, with whether each has a notch and whether it is the Mac's own.
    static func systemDisplays() -> [IslandDisplay] {
        let displays: [IslandDisplay] = NSScreen.screens.compactMap { screen in
            IslandPanelController.displayID(of: screen).map {
                IslandDisplay(id: $0, hasNotch: screen.safeAreaInsets.top > 0, isBuiltIn: CGDisplayIsBuiltin($0) != 0)
            }
        }
        // The Mac's own display must never be left without an island because of a screen that could not be identified.
        if displays.isEmpty, !NSScreen.screens.isEmpty { return [IslandDisplay(id: fallbackID, hasNotch: false, isBuiltIn: true)] }
        return displays
    }

    func start() {
        reconcile()
        guard !isObserving else { return }
        isObserving = true
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        // A display that slept and woke may have lost its window's place.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        observeSetting()
    }

    func shutdown() {
        isObserving = false
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        for island in islands.values { island.shutdown() }
        islands = [:]
        models = [:]
    }

    /// The model of one display's island (nil if it has none).
    func model(for display: UInt32) -> IslandModel? { models[display] }

    /// Gives each wanted display an island and takes it from each that is not wanted any more.
    func reconcile() {
        let wanted = DisplaySelection.shown(on: connectedDisplays(), everyDisplay: model.settings.settings.showOnOtherDisplays)
        for (id, island) in islands where !wanted.contains(id) {
            island.shutdown()
            islands[id] = nil
            models[id] = nil
        }
        // The islands that stay are checked: still in place and on screen.
        for (id, island) in islands where wanted.contains(id) { island.refresh() }
        for id in wanted where islands[id] == nil {
            let displayModel = model.makeDisplayModel()
            let island = makeIsland(id, displayModel)
            islands[id] = island
            models[id] = displayModel
            island.show()
        }
    }

    /// The setting can change at any time (in Settings), and then displays are added or taken away at once.
    private func observeSetting() {
        guard isObserving else { return }
        withObservationTracking {
            _ = model.settings.settings.showOnOtherDisplays
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isObserving else { return }
                self.reconcile()
                self.observeSetting()
            }
        }
    }
}
