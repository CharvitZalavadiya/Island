import AppKit
import Foundation
import Observation
import IslandCore

/// Watches the Control key for the voice assistant while voice is on in Settings, and only then.
///
/// IT FOLLOWS THE SWITCH LIVE. Turning "Double-tap Control to talk" on in Settings starts the Control monitor at once; turning it
/// off stops the monitor AND cancels any session under way (the microphone goes off, the banner goes), so nothing the person
/// switched off keeps listening. Any other setting changing leaves the monitor as it is.
///
/// INPUT MONITORING. The monitor cannot start without that permission, and macOS asks for it in a dialog of its own while
/// `start` has already said no. So while voice is on and the monitor is not running, it tries again every `retrySeconds`
/// seconds and whenever Island becomes the active app (the person coming back to its Settings), until it starts or voice is
/// switched off; then the timer and the subscription go. Trying again is safe to repeat: `ControlKeyMonitor.start` asks macOS
/// only once and otherwise just checks. Whether macOS lets an app see keys it was allowed after launch without reopening it is
/// not known, so the notice says to reopen Island if a double-tap still does nothing.
///
/// TOLD ONCE. A start that fails shows `inputMonitoringNotice` once (through `VoiceController.showNotice`, which goes by itself
/// and is not a session); the tries after it say nothing more. When a later try succeeds, the notice is taken away if it is still
/// the card showing (`VoiceController.dismissNotice`). Switching voice off and on again is a new start and may tell it again.
///
/// The monitor is made once, at `init`, by `makeSource` (the real `ControlKeyMonitor` in the app, a fake in tests); making it
/// touches nothing: only `start` does.
@MainActor
final class VoiceTrigger {
    /// Subscribes `action` to "Island became the active app" and returns a closure that ends the subscription.
    typealias Activations = (_ action: @escaping @MainActor () -> Void) -> () -> Void

    /// How long to wait before trying to start the monitor again while Input Monitoring is not allowed.
    nonisolated static let retrySeconds: TimeInterval = 5
    /// What the person is told when the Control key cannot be watched.
    nonisolated static let inputMonitoringNotice =
        "Island may not watch the Control key yet. Allow it in System Settings › Privacy & Security › Input Monitoring. If a double-tap still does nothing, reopen Island."

    /// The Control monitor is running: a double tap reaches the voice assistant.
    private(set) var isWatching = false

    private let settings: SettingsStore
    private let voice: VoiceController
    private let source: ControlTapSource
    private let schedule: VoiceController.Schedule
    private let activations: Activations

    private var isFollowing = false
    /// The switch as last applied, so only a change of it does anything.
    private var wasEnabled = false
    private var noticeShown = false
    private var cancelRetry: (() -> Void)?
    private var endActivations: (() -> Void)?

    /// `makeSource(onDoubleTap)` makes the Control monitor; its double tap goes to `voice.doubleTapped()`. `schedule` is the
    /// retry's timer and `activations` the "Island became active" notice (both injectable, so tests wait for nothing).
    init(
        settings: SettingsStore, voice: VoiceController,
        makeSource: (_ onDoubleTap: @escaping @MainActor () -> Void) -> ControlTapSource,
        schedule: @escaping VoiceController.Schedule = { delay, action in VoiceController.systemSchedule(delay, action) },
        activations: @escaping Activations = { action in VoiceTrigger.systemActivations(action) }
    ) {
        self.settings = settings
        self.voice = voice
        self.schedule = schedule
        self.activations = activations
        source = makeSource { [weak voice] in voice?.doubleTapped() }
    }

    /// Called once at launch: applies the switch as it is now and follows it from then on.
    func start() {
        guard !isFollowing else { return }
        isFollowing = true
        follow()
    }

    /// Island is quitting: the monitor stops, any retry ends and the switch is no longer followed. (The session itself is ended
    /// by `VoiceController.shutdown`.)
    func shutdown() {
        isFollowing = false
        stopWatching()
    }

    /// Reads the switch, applies it, and sets itself up to read it again when the settings change.
    private func follow() {
        guard isFollowing else { return }
        let enabled = withObservationTracking {
            settings.settings.voiceEnabled
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        apply(enabled)
    }

    private func apply(_ enabled: Bool) {
        let turnedOn = enabled && !wasEnabled
        let turnedOff = !enabled && wasEnabled
        wasEnabled = enabled
        if enabled {
            if turnedOn { noticeShown = false }
            // Already watching, or a retry is waiting: another setting changed, nothing to do.
            guard !isWatching, cancelRetry == nil else { return }
            tryToStart()
        } else {
            stopWatching()
            if turnedOff { voice.cancel() }
        }
    }

    /// Starts the monitor; if macOS does not allow it, says so (once) and waits to try again.
    private func tryToStart() {
        stopRetrying()
        // The switch is read here, not passed in: a retry that fires after voice was switched off must not start anything.
        guard isFollowing, settings.settings.voiceEnabled, !isWatching else { return }
        if source.start() {
            isWatching = true
            // Allowed at last: a notice still asking for it would now be wrong (it goes only if it is still the card showing).
            if noticeShown { voice.dismissNotice(Self.inputMonitoringNotice) }
            return
        }
        if !noticeShown {
            noticeShown = true
            voice.showNotice(Self.inputMonitoringNotice)
        }
        cancelRetry = schedule(Self.retrySeconds) { [weak self] in self?.tryToStart() }
        endActivations = activations { [weak self] in self?.tryToStart() }
    }

    private func stopRetrying() {
        cancelRetry?()
        cancelRetry = nil
        endActivations?()
        endActivations = nil
    }

    private func stopWatching() {
        stopRetrying()
        guard isWatching else { return }
        source.stop()
        isWatching = false
    }

    /// The app's "Island became active": AppKit's notification, on the main queue.
    nonisolated static func systemActivations(_ action: @escaping @MainActor () -> Void) -> () -> Void {
        let center = NotificationCenter.default
        let token = center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
        return { center.removeObserver(token) }
    }
}
