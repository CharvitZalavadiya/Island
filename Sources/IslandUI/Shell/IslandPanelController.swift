import AppKit
import SwiftUI
import IslandCore

/// A borderless panel that floats just above the menu bar without taking focus from other apps.
final class IslandPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        isFloatingPanel = true
        level = IslandWindowLevel.island
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        // So that mouse movements over the island reach the app's own event monitor (hover detection, see
        // `IslandPanelController.startPointerMonitoring`); movements over other apps' windows reach the global one.
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Hosts the SwiftUI content and reports pointer movement and clicks.
final class PanelContentView: NSView {
    var onPointerEntered: (() -> Void)?
    var onPointerExited: (() -> Void)?
    var onClick: (() -> Void)?
    private var trackingArea: NSTrackingArea?
    var onContextMenu: ((NSEvent) -> Void)?
    var onDragEntered: (() -> Void)?
    var onDragExited: (() -> Void)?
    var onDropFiles: (([URL]) -> Void)?
    /// While true (island collapsed, no agent banner) this view takes the mouse itself, so a click always reaches `onClick`.
    /// See `IslandPanelController.shouldInterceptMouse`. The pointer's arrival and departure are reported either way: they come
    /// from this view's own tracking area, which does not depend on hit testing.
    var interceptsMouse = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("PanelContentView is created in code")
    }

    // Files dropped on the island go to the shelf. Reporting `.copy` tells the sender the originals stay where they are.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDragEntered?()
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragExited?()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = (sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }

    /// Reports the pointer arriving and leaving. `.activeAlways` is what makes this work while Island is in the
    /// background, which is nearly always: a window only gets mouse-moved events while its app is active.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onPointerEntered?() }
    override func mouseExited(with event: NSEvent) { onPointerExited?() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        interceptsMouse ? (frame.contains(point) ? self : nil) : super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) { onClick?(); super.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { onContextMenu?(event) }
}

/// What the voice banner's check step does with the keyboard when the voice phase changes (see
/// `IslandPanelController.voiceKeyboardStep`).
enum VoiceKeyboardStep: Equatable {
    /// The check step began: the island takes the keyboard, so Return and Esc reach it and not the app in front.
    case take
    /// The session ended with nothing run (cancelled, cleared) or failed: the keyboard goes back to the app the person was in.
    case giveBack
}

/// What the panel does with a key during the voice check step (see `IslandPanelController.voiceKeyAction`).
enum VoiceKeyHandling: Equatable {
    /// Return: run the command now.
    case send
    /// Esc: drop it; nothing has run.
    case cancel
    /// The check step's key, but not one to act on (a repeat, or Return too soon after the step began): it is taken, so it
    /// reaches no other app, and nothing happens.
    case swallow
}

/// What a click on the panel's own view does (see `IslandPanelController.clickAction`).
enum IslandClick: Equatable {
    /// Puts the calendar alert away.
    case dismissAlert
    /// Puts a voice notice away (`VoiceController.dismissNotice`).
    case dismissNotice
    /// Tells the state machine (which opens a closed island).
    case open
    case nothing
}

@MainActor
public final class IslandPanelController: NSObject {
    private let model: IslandModel
    private let services: IslandServices
    private var machine: ExpansionStateMachine
    private let panel = IslandPanel()
    private let content = PanelContentView(frame: .zero)
    /// Taking the keyboard and giving it back, shared by focus mode and the island's own shortcuts.
    private let activation: AppActivating
    /// Focus mode's blurred backdrop and keyboard handling (see `FocusStage`).
    private let focusStage: FocusStage
    private var keyboardMonitors: [Any] = []
    private var collapseTimer: Timer?
    /// Runs only while the island is open or pinned, to notice Mission Control appearing over it (or going away).
    private var suspensionTimer: Timer?
    private var scrollMonitor: Any?
    private var pointerMonitors: [Any] = []
    private var pointerIsOverIsland = false
    // Dragging files toward the notch (see `startFileDragMonitoring`).
    private var fileDrag = FileDragDetector()
    private var dragWatchTimer: Timer?
    /// How far from the closed island (sideways, and downwards from the top of the screen) a dragged file opens the Shelf.
    private static let fileDragReach = CGSize(width: 170, height: 90)
    private var scrollAccumulator: CGFloat = 0
    private var scrollDidSwitch = false
    /// The voice phase `modelDidChange` saw last, so it knows when the check step begins and ends.
    private var voicePhaseSeen: VoicePhase?
    /// The keyboard goes back to the person's app when the voice session ends with nothing run or failed: the island took it for
    /// the check step (or the island closed during the session while it had the keyboard). Not when the island already had it
    /// (the person was in it, or focus mode). Cleared whenever it is given back.
    private var voiceHoldsKeyboard = false
    /// When the current check step began, on the clock of key events (seconds since the Mac started): when the panel took the
    /// keyboard for it, or found it already had it. nil outside the check step (and in the moment before it is set, when
    /// Return is held back too).
    private var voiceCheckStepStartedAt: TimeInterval?
    /// Whether the voice banner holds a calendar alert's countdown (`AlertScheduler.holdDismiss(_:for: .voice)`).
    private var voiceHoldsAlert = false

    init(model: IslandModel, services: IslandServices, displayID: UInt32? = nil, activation: AppActivating? = nil) {
        self.model = model
        self.services = services
        self.displayID = displayID
        let settings = model.settings.settings
        machine = ExpansionStateMachine(hoverOpens: settings.hoverOpens, collapseDelay: settings.collapseDelay)
        let activation = activation ?? SystemAppActivation(tracker: PreviousAppTracker())
        self.activation = activation
        focusStage = FocusStage(activation: activation)
        super.init()
        // Escape or a click outside the card ended focus mode: clearing the flag puts the island back as it was.
        focusStage.onExit = { [weak self] in self?.model.isFocusView = false }
        // During the voice check step Esc cancels the spoken command, not focus mode, whichever key monitor sees it first.
        focusStage.yieldsEscape = { [weak self] in self?.model.voice?.phase == .confirming }

        let hosting = NSHostingView(rootView: RootView(model: model, services: services))
        hosting.sizingOptions = []
        hosting.frame = content.bounds
        hosting.autoresizingMask = [.width, .height]
        content.addSubview(hosting)
        panel.contentView = content

        // Hovering comes from two sources that share one state: the tracking area (works while Island is in the
        // background) and the mouse monitors (see `startPointerMonitoring`), which repair a state that has gone stale.
        // Before the island decides to open it checks whether Mission Control is on screen, because it must stay
        // closed there (the wings with the mascot and time may stay: they follow what is live, not the mode).
        // The pointer over the island holds an event banner's countdown (and an agent banner's); a click on the closed island's
        // event banner dismisses it instead of opening the island. While an agent banner or the voice banner shows, clicks go to its
        // buttons instead (see `shouldInterceptMouse`), so `onClick` is not reached.
        content.onPointerEntered = { [weak self] in self?.setPointerOverIsland(true) }
        content.onPointerExited = { [weak self] in
            guard let self else { return }
            // A tracking region can report an exit while the pointer is still inside (the panel keeps changing size),
            // so where the pointer really is decides.
            if self.pointerIsReallyOverIsland() { return }
            self.setPointerOverIsland(false)
        }
        content.onClick = { [weak self] in
            guard let self else { return }
            // A click on an agent banner's or the voice banner's background (handed on by the hosting view) stops here, before
            // anything is asked.
            let bannerShows = Self.bannerOwnsPointer(self.model)
            let notice = self.model.voice.flatMap { $0.isNotice ? $0.message : nil }
            let action = Self.clickAction(mode: self.model.mode, hasAlert: self.model.alert != nil, hasAgentBanner: bannerShows,
                                          hasNotice: notice != nil)
            guard action != .nothing else { return }
            self.refreshSuspension()
            switch action {
            case .dismissAlert: self.services.alerts.dismissNow()
            case .dismissNotice: if let notice { self.services.voice.dismissNotice(notice) }
            case .open: self.send(.clicked)
            case .nothing: break
            }
        }
        content.onContextMenu = { [weak self] event in self?.showContextMenu(for: event) }
        // Dragging files toward the notch opens the island on the Shelf tab (whatever tab it was on, even if it is
        // already open or pinned), and dropping them stashes them. With the Shelf tab switched off, nothing happens.
        content.onDragEntered = { [weak self] in
            guard let self, self.model.acceptsFileDrops, !self.model.isFocusView else { return }
            self.refreshSuspension()
            self.model.fileDragEntered()
            self.send(.clicked)
        }
        content.onDragExited = { [weak self] in self?.send(.pointerExited) }
        content.onDropFiles = { [weak self] urls in
            self?.services.shelf.add(urls: urls)
        }
    }

    public func show() {
        updateFrame()
        panel.orderFrontRegardless()
        observeModel()
        startPointerMonitoring()
        startFileDragMonitoring()
        startKeyboardMonitoring()
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.handleScroll(event) }
            return event
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateFrame() }
        }
    }

    private var screenObserver: Any?
    private var isShutDown = false

    /// Puts the panel back where it belongs and on screen.
    func refresh() {
        guard !isShutDown else { return }
        updateFrame()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
    /// Whether the island is open (or pinned) right now. The coordinator asks before it takes a display's island away.
    var isOpen: Bool { model.mode == .expanded || model.isPinned || model.isFocusView }

    /// Takes this island off its display and stops everything it watches (its display was unplugged, or the island was switched
    /// off for other displays).
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        if model.isFocusView {
            model.isFocusView = false
            focusStage.hide(restoreFocus: false)
        }
        for monitor in pointerMonitors + keyboardMonitors { NSEvent.removeMonitor(monitor) }
        pointerMonitors = []
        keyboardMonitors = []
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        collapseTimer?.invalidate()
        suspensionTimer?.invalidate()
        dragWatchTimer?.invalidate()
        collapseTimer = nil
        suspensionTimer = nil
        dragWatchTimer = nil
        // The pointer was over this island: the banners' countdowns are no longer held by it.
        if pointerIsOverIsland {
            services.alerts.holdDismiss(false)
            services.agents.holdBanner(false)
            pointerIsOverIsland = false
        }
        panel.orderOut(nil)
        panel.close()
    }

    /// The panel's frame, for tests.
    var panelFrame: CGRect { panel.frame }
    var isPanelVisible: Bool { panel.isVisible }

    // MARK: Hovering

    /// Watches mouse movements, in this app and in others, and keeps the pointer state right if the tracking area missed
    /// or mis-reported something (for example while another window of Island, like Settings, is the key window). It
    /// cannot replace the tracking area: movements over Island's own panel are only delivered to it while Island is the
    /// active app, which it almost never is.
    private func startPointerMonitoring() {
        guard pointerMonitors.isEmpty else { return }
        let moved: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: moved) {
            pointerMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { event in
            moved(event)
            return event
        }) {
            pointerMonitors.append(local)
        }
    }

    private func pointerIsReallyOverIsland() -> Bool {
        // A pointer pushed against the top edge of the screen sits exactly on the panel's top edge, which a plain
        // `contains` would count as outside, so the test is a point wider on every side.
        panel.frame.insetBy(dx: -1, dy: -1).contains(NSEvent.mouseLocation)
    }

    /// A mouse movement was seen (by the monitors, which only get events while Island is the active app or the pointer is
    /// over another app): repair the state if it no longer matches where the pointer is.
    private func pointerMoved() {
        setPointerOverIsland(pointerIsReallyOverIsland())
    }

    /// The single place the pointer state changes, whether the news came from the tracking area or the monitors.
    private func setPointerOverIsland(_ inside: Bool) {
        // In focus mode the island is not under the pointer's control: what it knew before stays, and the first movement after
        // focus mode ends puts it right (it closes after its usual delay if the pointer is not over it).
        guard !model.isFocusView else { return }
        guard inside != pointerIsOverIsland else { return }
        pointerIsOverIsland = inside
        // The pointer over the island holds a banner's countdown (a calendar alert's and an agent's), and lets it go on leaving.
        if inside {
            refreshSuspension()
            services.alerts.holdDismiss(true)
            services.agents.holdBanner(true)
            // An agent's banner (or the voice banner) owns the pointer while it shows: hovering it only holds its countdown (so
            // the person can read and answer), it must not open the whole island over the question. `holdBanner` is about the
            // agent banner only: the voice banner's check step is not held by the pointer.
            if Self.hoverMayOpen(hasAgentBanner: Self.bannerOwnsPointer(model)) { send(.pointerEntered) }
        } else {
            services.alerts.holdDismiss(false)
            services.agents.holdBanner(false)
            send(.pointerExited)
        }
    }

    // MARK: Dragging files toward the notch

    /// While files are dragged from another app (Finder, say), the island opens on the Shelf as soon as the pointer comes
    /// near the notch, whatever tab was open last and whatever the hover setting says, so the files can be dropped
    /// straight onto it. Without this the pointer has to reach the small closed island itself, and dragging to the top of
    /// the screen can bring up Mission Control first.
    ///
    /// A drag is recognised the way other drop-zone apps do it: the drag pasteboard changes after the mouse button went
    /// down and holds file URLs. (The pasteboard also keeps the files of an older drag, so it cannot be looked at alone.)
    private func startFileDragMonitoring() {
        let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseButtonWentDown() }
        }
        let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseButtonWentUp() }
        }
        pointerMonitors.append(contentsOf: [down, up].compactMap { $0 })
    }

    /// The button went down somewhere. While it stays down, a light timer watches for a drag of files: while a drag
    /// session is running the system does not reliably hand drag events to global monitors, so the pointer position and
    /// the drag pasteboard are looked at directly. The timer only exists while a button is held.
    private func mouseButtonWentDown() {
        fileDrag.buttonWentDown(pasteboardChangeCount: NSPasteboard(name: .drag).changeCount)
        guard dragWatchTimer == nil else { return }
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchDrag() }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragWatchTimer = timer
    }

    private func mouseButtonWentUp() {
        if NSEvent.pressedMouseButtons & 1 == 0 { watchDrag() }
    }

    private func watchDrag() {
        let held = NSEvent.pressedMouseButtons & 1 != 0
        let board = NSPasteboard(name: .drag)
        let reach = Self.fileDragReach
        let result = fileDrag.poll(
            buttonHeld: held, pasteboardChangeCount: board.changeCount,
            pasteboardHasFiles: { board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) },
            pointer: NSEvent.mouseLocation, zone: panel.frame.insetBy(dx: -reach.width, dy: -reach.height))
        if !held {
            dragWatchTimer?.invalidate()
            dragWatchTimer = nil
        }
        switch result {
        case .nothing:
            break
        case .nearNotch:
            guard model.mode == .collapsed, model.acceptsFileDrops, !model.isFocusView else { return }
            refreshSuspension()
            guard !machine.isSuspended else { return }
            model.fileDragEntered()
            send(.clicked)
        case .ended:
            // The files were not dropped on the island, so it closes again (a drop on it keeps it open until the
            // pointer leaves).
            guard model.mode == .expanded, !panel.frame.insetBy(dx: -1, dy: -1).contains(NSEvent.mouseLocation) else { return }
            pointerIsOverIsland = false
            send(.pointerExited)
        }
    }

    // MARK: Expansion

    private func send(_ event: ExpansionEvent) {
        // The island's open or closed state does not change while focus mode shows, so it is the same when focus mode ends.
        guard !model.isFocusView else { return }
        apply(machine.handle(event))
    }

    /// Runs what the state machine asked for (a collapse timer), and shows the mode it settled on.
    private func apply(_ effect: ExpansionEffect) {
        switch effect {
        case .none:
            break
        case .cancelCollapse:
            collapseTimer?.invalidate()
            collapseTimer = nil
        case .scheduleCollapse(let delay):
            collapseTimer?.invalidate()
            collapseTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.send(.collapseDelayElapsed) }
            }
        }
        if model.mode != machine.mode {
            model.mode = machine.mode
            // Opening the island is a good moment to re-read whether the Mac is being kept awake.
            if machine.mode == .expanded {
                services.keepAwake.refresh()
            } else if Self.voiceDefersKeyboard(phase: model.voice?.phase) {
                // Closing during a voice session: in the check step its Return and Esc must still reach the island, and once the
                // command runs the app it opens takes the front itself. The keyboard goes back when the session ends with
                // nothing run or failed (`syncVoiceKeyboard`), not now.
                if panel.isKeyWindow { voiceHoldsKeyboard = true }
            } else {
                giveKeyboardBack()
            }
        }
        updateSuspensionWatch()
    }

    // MARK: Mission Control

    /// Asks macOS whether Mission Control is showing and tells the state machine, which closes the island if so.
    private func refreshSuspension() {
        apply(machine.setSuspended(MissionControl.isActive()))
    }

    /// A pinned island that Mission Control closed must come back when it ends, so the check keeps running while the
    /// island is pinned even though it is closed; otherwise it runs only while the island is open. An idle,
    /// closed island checks nothing at all.
    private func updateSuspensionWatch() {
        let needed = machine.mode == .expanded || machine.isPinned
        if needed, suspensionTimer == nil {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSuspension() }
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            suspensionTimer = timer
        } else if !needed {
            suspensionTimer?.invalidate()
            suspensionTimer = nil
        }
    }

    // MARK: Frame

    /// Resizes the panel with the standard window animation.
    private func setPanelFrame(_ frame: CGRect) {
        // The standard window resize animation: it keeps the pointer-tracking region in step with the window. (An
        // `animator()`-driven resize with custom timing looked smoother on paper but lost the pointer after a few
        // open/close cycles, so hovering stopped opening the island.)
        panel.setFrame(frame, display: true, animate: panel.isVisible)
    }

    /// The display this island belongs to: the screen with this number (see `displayID(of:)`), or nil for the home display (the
    /// one with a notch, else the first). With several displays each has an island of its own (`IslandDisplaysController`).
    let displayID: UInt32?

    static func displayID(of screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// The display this island is on; nil when that display is no longer connected (it is being removed then).
    private func targetScreen() -> NSScreen? {
        if let displayID { return NSScreen.screens.first { Self.displayID(of: $0) == displayID } }
        // The Mac's own screen, else one with a notch, else the screen with the menu bar (the first one), not whichever has the keyboard focus.
        return NSScreen.screens.first { Self.displayID(of: $0).map { CGDisplayIsBuiltin($0) != 0 } ?? false }
            ?? NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first ?? NSScreen.main
    }

    /// Set for a copy started with `--simulate-no-notch`: shows the artificial notch even on a screen that has a real one.
    var simulatesNoNotch = false

    private func updateFrame() {
        guard let screen = targetScreen() else { return }
        let realNotch = simulatesNoNotch ? nil : NotchGeometry.notchRect(
            screenFrame: screen.frame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxLeftWidth: screen.auxiliaryTopLeftArea?.width ?? 0,
            auxRightWidth: screen.auxiliaryTopRightArea?.width ?? 0)
        // No notch (an Intel Mac, an older MacBook, an external display): Island draws an artificial one, as tall as the
        // menu bar and about as wide as a real notch, so everything else works exactly as it does around a real one.
        let menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
        let notch: CGRect = realNotch ?? NotchGeometry.artificialNotch(screenFrame: screen.frame, menuBarHeight: menuBarHeight)
        model.topInset = notch.height

        let frame: CGRect
        if model.isFocusView {
            // A big card in the middle of the screen, hanging clear below the notch (it ran into the notch when it was centred in
            // the whole screen); the content is laid out at that size.
            frame = NotchGeometry.focusFrame(screenFrame: screen.frame, topInset: notch.height)
            if model.contentSize != frame.size { model.contentSize = frame.size }
            focusStage.move(to: screen.frame)
        } else {
            switch model.mode {
            case .collapsed:
                // The order of `IslandBanner.shown`: a voice session's banner, an agent's, a calendar alert (it waits for both to go,
                // see `AlertScheduler`), then a voice notice.
                if let size = Self.bannerSize(for: model) {
                    frame = NotchGeometry.alertFrame(notch: notch, screenFrame: screen.frame, size: size)
                } else if model.alert != nil {
                    frame = NotchGeometry.alertFrame(notch: notch, screenFrame: screen.frame, size: NotchGeometry.alertSize)
                } else {
                    let wings = WingLayout.widths(for: model.activities)
                    frame = NotchGeometry.collapsedFrame(
                        notch: notch, screenFrame: screen.frame, leftWing: wings.left, rightWing: wings.right)
                }
            case .expanded:
                // Max mode is most of the screen; the content is laid out at that size too (RootView reads it from the model).
                let size = model.isMax
                    ? NotchGeometry.maxSize(screenFrame: screen.frame, minimum: IslandMetrics.expandedSize)
                    : IslandMetrics.expandedSize
                if model.contentSize != size { model.contentSize = size }
                frame = NotchGeometry.expandedFrame(notch: notch, screenFrame: screen.frame, size: size)
            }
        }
        content.interceptsMouse = Self.shouldInterceptMouse(mode: model.mode, isFocusView: model.isFocusView, hasAgentBanner: Self.bannerOwnsPointer(model))
        if panel.frame != frame {
            setPanelFrame(frame)
        }
    }

    /// Whether a banner that has buttons (an agent's, or a voice session's) is up and owns the pointer: it is passed as
    /// `hasAgentBanner` to the three rules below, so they need no change for the voice banner. A voice notice does not own it: like
    /// a calendar alert, hovering may open the island and a click puts it away.
    static func bannerOwnsPointer(_ model: IslandModel) -> Bool {
        model.agentBanner != nil || model.voiceSessionShows
    }

    /// The size of the voice or agent banner the closed island shows, if it shows one: chosen by `IslandBanner.shown`, the same
    /// order RootView draws with, so the frame always fits the banner on screen. (A calendar alert is sized by the caller.)
    static func bannerSize(for model: IslandModel) -> CGSize? {
        switch IslandBanner.shown(in: model) {
        case .voice(let card)?: NotchGeometry.voiceBannerSize(for: card)
        case .agent(let card)?: NotchGeometry.agentBannerSize(for: card)
        case .alert?, nil: nil
        }
    }

    /// Whether the closed island takes every click itself (so a click opens it, or dismisses a calendar alert) instead of letting
    /// SwiftUI have it. Not while an agent's banner (or the voice banner) shows: its Allow, Deny, option and X buttons must get their clicks, and a
    /// click on the banner away from them does nothing (see `clickAction`).
    nonisolated static func shouldInterceptMouse(mode: IslandMode, isFocusView: Bool, hasAgentBanner: Bool) -> Bool {
        mode == .collapsed && !isFocusView && !hasAgentBanner
    }

    /// Whether the pointer reaching the island may open it. Not while an agent's banner shows (see `setPointerOverIsland`).
    nonisolated static func hoverMayOpen(hasAgentBanner: Bool) -> Bool { !hasAgentBanner }

    /// What a click that reaches the panel's own view (`PanelContentView.onClick`) does.
    ///
    /// The closed island takes every click itself: one on a calendar alert dismisses it, one on a voice notice (`hasNotice`, shown
    /// only when nothing else is) dismisses that, any other opens the island. While an agent's banner shows, the island does not
    /// take clicks (they go to the banner's buttons), but the hosting view hands a click that no button took (one on the banner's
    /// background) on to the panel's view all the same: that click does nothing, so it neither opens the island under the pointer
    /// nor dismisses anything. On the open island a click is passed on as before (the state machine ignores it).
    nonisolated static func clickAction(mode: IslandMode, hasAlert: Bool, hasAgentBanner: Bool, hasNotice: Bool = false) -> IslandClick {
        guard mode == .collapsed else { return .open }
        if hasAgentBanner { return .nothing }
        if hasAlert { return .dismissAlert }
        return hasNotice ? .dismissNotice : .open
    }

    /// Re-runs `modelDidChange` whenever the mode, the live activities, a banner or the settings change.
    private func observeModel() {
        withObservationTracking {
            _ = model.activities
            _ = model.alert
            _ = model.agentBanner
            _ = model.voice
            _ = model.mode
            _ = model.settings.settings
            _ = model.isPinned
            _ = model.isMax
            _ = model.isFocusView
        } onChange: { [weak self] in
            // `onChange` fires before the new value lands, so hop to the next main-actor turn.
            Task { @MainActor [weak self] in
                guard let self, !self.isShutDown else { return }
                self.modelDidChange()
                self.observeModel()
            }
        }
    }

    private func modelDidChange() {
        syncFocusStage()
        let settings = model.settings.settings
        machine.hoverOpens = settings.hoverOpens
        machine.collapseDelay = settings.collapseDelay
        // Max mode is only a bigger size: the island still closes by itself when the pointer leaves, unless it is pinned.
        if model.isPinned != machine.isPinned { apply(machine.setPinned(model.isPinned)) }
        updateFrame()
        syncVoiceKeyboard()
        syncAlertHold()
    }

    /// A calendar alert already on screen when the voice banner covers it keeps its countdown until the voice banner has gone,
    /// so it is not dismissed unseen (it would never be announced again). Only on a change: releasing restarts the countdown.
    /// A notice never covers an alert (the alert shows over it), so it holds nothing.
    private func syncAlertHold() {
        let voiceShows = model.voiceSessionShows
        guard voiceShows != voiceHoldsAlert else { return }
        voiceHoldsAlert = voiceShows
        services.alerts.holdDismiss(voiceShows, for: .voice)
    }

    // MARK: The voice check step's keyboard

    /// The voice banner's check step takes the keyboard when it begins, so Return (send now) and Esc (cancel) reach the island
    /// alone and never the app in front. Listening never takes it: the person may be typing elsewhere. A click on the banner's
    /// buttons takes nothing either (`clickedIsland`). The keyboard goes back only when the session ends with nothing run or
    /// failed: once the command runs, the app it opens (or iTerm) takes the front itself, and bringing the old app back could hide
    /// it. After done, the island keeps the keyboard only until that app comes forward; if it never does, it is given back when
    /// the banner goes (`giveKeyboardBack` does nothing once another app is in front).
    private func syncVoiceKeyboard() {
        let phase = model.voice?.phase
        let step = Self.voiceKeyboardStep(from: voicePhaseSeen, to: phase)
        voicePhaseSeen = phase
        if phase != .confirming { voiceCheckStepStartedAt = nil }
        switch step {
        case .take?:
            // Return is held back for a moment from now (`voiceKeyAction`), whoever had the keyboard: keys typed for another app,
            // or for a text box in the island, must not send what has not been read.
            voiceCheckStepStartedAt = ProcessInfo.processInfo.systemUptime
            // Already the island's (the person is in the open island, or focus mode): it stays so after the step.
            guard !panel.isKeyWindow else { return }
            takeKeyboard()
            voiceHoldsKeyboard = true
        case .giveBack?:
            guard voiceHoldsKeyboard else { return }
            voiceHoldsKeyboard = false
            giveKeyboardBack()
        case nil:
            break
        }
    }

    /// What a change of the voice phase does with the keyboard: take it when the check step begins; give it back when the session
    /// ends with nothing run (cancelled, or the banner cleared) or failed; nothing otherwise (a tick of the countdown, listening,
    /// working, done: the opened app takes the front itself).
    nonisolated static func voiceKeyboardStep(from old: VoicePhase?, to new: VoicePhase?) -> VoiceKeyboardStep? {
        if new == .confirming { return old == .confirming ? nil : .take }
        guard old != new else { return nil }
        return new == nil || new == .failed ? .giveBack : nil
    }

    /// Whether the island closing leaves the keyboard where it is during this voice phase (the check step, or a command that runs
    /// or has run): `syncVoiceKeyboard` gives it back when the session ends with nothing run or failed.
    nonisolated static func voiceDefersKeyboard(phase: VoicePhase?) -> Bool {
        phase == .confirming || phase == .working || phase == .done
    }

    /// The modifier keys that make Return or Esc something else (Caps Lock and the keypad's own flag do not count).
    nonisolated static let voiceKeyModifiers: NSEvent.ModifierFlags = [.shift, .control, .option, .command, .function]

    /// What a key does while the voice banner shows. Only during the check step, only Return, the keypad's Enter and Esc, and
    /// only with no modifier key held (nil: not the voice banner's key, it goes on as usual):
    /// - Esc cancels at once; a repeat of it is swallowed.
    /// - Return or Enter sends, except: a repeat (a key held down), or a press less than `AnswerGate.seconds` after the check step
    ///   began (or before its start is known), is swallowed (taken, nothing happens): it may have been typed for another app, or
    ///   for a text box in the island, before the person read the words. While a text box in the island is being typed into
    ///   (`isTyping`), Return is the text box's (nil), and the person can click Send.
    /// The send when the countdown ends is the controller's own and is not held back.
    nonisolated static func voiceKeyAction(
        phase: VoicePhase?, keyCode: UInt16, isRepeat: Bool, modifiers: NSEvent.ModifierFlags,
        secondsSinceCheckStep: TimeInterval?, isTyping: Bool
    ) -> VoiceKeyHandling? {
        guard phase == .confirming, let action = VoiceKeys.action(forKeyCode: keyCode),
              modifiers.intersection(voiceKeyModifiers).isEmpty else { return nil }
        switch action {
        case .cancel:
            return isRepeat ? .swallow : .cancel
        case .send:
            if isTyping { return nil }
            guard !isRepeat, let seconds = secondsSinceCheckStep, seconds >= AnswerGate.seconds else { return .swallow }
            return .send
        }
    }

    // MARK: Keyboard shortcuts

    /// The island only gets key presses while it has the keyboard, and it does not take it by itself: hovering the notch must
    /// not steal the typing from the app you are in. So a click on the island takes the keyboard (as a click in any window
    /// does), and the keyboard goes back to your app when the island closes. While it has the keyboard, F opens focus mode, M
    /// switches Max, P pins, and ⌘, opens Settings (see `IslandShortcuts`).
    private func startKeyboardMonitoring() {
        guard keyboardMonitors.isEmpty else { return }
        // (Focus mode watches Escape with a monitor of its own; the order of the two does not matter, as it leaves Escape to the
        // voice check step while that shows: `FocusStage.yieldsEscape`.)
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handleShortcut(event) ?? false }
            return consumed ? nil : event
        }) { keyboardMonitors.append(keys) }
        if let clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.clickedIsland(event) }
            return event
        }) { keyboardMonitors.append(clicks) }
    }

    /// Returns whether the key was a shortcut and was acted on.
    private func handleShortcut(_ event: NSEvent) -> Bool {
        // The voice check step first: Return sends and Esc cancels, and those keys stop here (the panel took the keyboard for the
        // step, see `syncVoiceKeyboard`), held back as `voiceKeyAction` says. Any other key goes on as usual.
        if event.window === panel, model.voice?.phase == .confirming {
            // When the key went down, on the same clock as the step's start (never later than now).
            let pressed = min(event.timestamp, ProcessInfo.processInfo.systemUptime)
            if let handling = Self.voiceKeyAction(
                phase: model.voice?.phase, keyCode: event.keyCode, isRepeat: event.isARepeat, modifiers: event.modifierFlags,
                secondsSinceCheckStep: voiceCheckStepStartedAt.map { pressed - $0 },
                isTyping: IslandKeyboard.isTyping(panel.firstResponder)) {
                switch handling {
                case .send: services.voice.send()
                case .cancel: services.voice.cancel()
                case .swallow: break
                }
                return true
            }
        }
        // Only keys meant for the island itself, and not while a dialog is up.
        guard event.window === panel, NSApp.modalWindow == nil else { return false }
        let handler = IslandShortcutHandler(model: model, openSettings: { [services] in services.showSettings() })
        return handler.handle(KeyPress(event), isTyping: IslandKeyboard.isTyping(panel.firstResponder))
    }

    /// A click on the island (open, or closed and about to open) is the person being "in" it: it takes the keyboard. A click on
    /// a closed island's banner (a calendar alert, an agent's Allow or Deny, a voice banner's button, or a voice notice) does not:
    /// the person stays in their app. (The voice check step has the keyboard already, from `syncVoiceKeyboard`, for its Return and
    /// Esc.)
    private func clickedIsland(_ event: NSEvent) {
        guard event.window === panel,
              Self.clickTakesKeyboard(mode: model.mode, isFocusView: model.isFocusView, hasAlert: model.alert != nil,
                                      hasAgentBanner: Self.bannerOwnsPointer(model), hasNotice: model.voice?.isNotice == true)
        else { return }
        takeKeyboard()
    }

    /// Whether a click on the panel takes the keyboard: exactly when `clickAction` says `.open`, which is always on the open
    /// island and, on the closed island, only when the click opens it. A click that dismisses a calendar alert or a voice notice,
    /// or lands on a banner's buttons, leaves the island closed, so taking the keyboard then would leave it in an invisible
    /// panel. Never in focus mode (the stage handles the keyboard there).
    nonisolated static func clickTakesKeyboard(mode: IslandMode, isFocusView: Bool, hasAlert: Bool, hasAgentBanner: Bool,
                                               hasNotice: Bool) -> Bool {
        guard !isFocusView else { return false }
        return clickAction(mode: mode, hasAlert: hasAlert, hasAgentBanner: hasAgentBanner, hasNotice: hasNotice) == .open
    }

    private func takeKeyboard() {
        guard !panel.isKeyWindow else { return }
        activation.activateIsland()
        panel.makeKey()
    }

    /// The island closed while it had the keyboard: the app the person was in gets it back. Not when another window of Island
    /// (Settings, a dialog) has it, nor when the person has already gone to another app.
    private func giveKeyboardBack() {
        guard !model.isFocusView, panel.isKeyWindow, NSApp.isActive, let app = activation.frontmostApplication else { return }
        activation.activate(app)
    }

    // MARK: Focus mode

    /// Starts or ends the blurred stage so it matches `model.isFocusView` (the stage ends itself on Escape or a click outside,
    /// and clears the flag; a button clears it too, and then the stage is ended here).
    private func syncFocusStage() {
        if model.isFocusView, !focusStage.isShowing {
            guard let screen = targetScreen() else {
                model.isFocusView = false
                return
            }
            focusStage.show(panel: panel, over: screen.frame)
        } else if !model.isFocusView, focusStage.isShowing {
            focusStage.hide(restoreFocus: true)
        }
    }

    // MARK: Swipe between tabs

    private func handleScroll(_ event: NSEvent) {
        // Sideways scrolling belongs to the page while the Browser tab is open.
        guard event.window === panel, model.mode == .expanded || model.isFocusView, model.selectedTab != .browser else { return }
        if event.phase == .began {
            scrollAccumulator = 0
            scrollDidSwitch = false
        }
        guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return }
        scrollAccumulator += event.scrollingDeltaX
        if !scrollDidSwitch, abs(scrollAccumulator) > 60 {
            model.selectAdjacentTab(scrollAccumulator < 0 ? 1 : -1)
            scrollDidSwitch = true
        }
        if event.phase == .ended || event.phase == .cancelled {
            scrollAccumulator = 0
            scrollDidSwitch = false
        }
    }

    // MARK: Right-click menu

    private func showContextMenu(for event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Island", action: #selector(quit), keyEquivalent: "").target = self
        NSMenu.popUpContextMenu(menu, with: event, for: content)
    }

    @objc private func openSettings() {
        services.showSettings()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
