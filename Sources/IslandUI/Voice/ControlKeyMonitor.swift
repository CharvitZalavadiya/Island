import AppKit
import CoreGraphics
import IslandCore

/// Anything that reports a double tap of Control. `ControlKeyMonitor` is the real one; tests and the app's wiring use this so
/// they need no keyboard permission.
@MainActor
protocol ControlTapSource: AnyObject {
    /// Starts listening. False when macOS has not given Input Monitoring permission (nothing is installed then).
    func start() -> Bool
    func stop()
}

/// Turns modifier-flag changes into the `ControlTapDetector`'s inputs.
///
/// WHAT "CONTROL ALONE" MEANS. Of the flags, only Shift, Control, Option, Command and Function (fn/globe) count, and only the
/// device-independent bits (left and right Control are the same key here). Caps Lock is not a held modifier but a switch, so
/// its state is ignored: with Caps Lock on, Control alone is still a tap; pressing or releasing Caps Lock is a key press like
/// any other and spoils a tap in progress.
///
/// - nothing → exactly Control: `.controlDown`.
/// - exactly Control → nothing: `.controlUp`.
/// - any other change of the set (Ctrl+Shift, Ctrl+Option, Shift released while Control stays, ...): `.otherKey`, and never
///   `.controlDown`, so a combination can never begin a tap. If Control leaves the set, `.controlUp` follows, so the
///   detector's press ends and does not swallow the next tap.
struct ControlFlagsInterpreter {
    private static let watched: NSEvent.ModifierFlags = [.shift, .control, .option, .command, .function]

    private var held: NSEvent.ModifierFlags = []
    private var capsLockOn = false

    mutating func inputs(forFlags flags: NSEvent.ModifierFlags) -> [ControlTapDetector.Input] {
        let now = flags.intersection(.deviceIndependentFlagsMask).intersection(Self.watched)
        let caps = flags.contains(.capsLock)
        let before = held
        let capsChanged = caps != capsLockOn
        held = now
        capsLockOn = caps

        if now == before {
            return capsChanged ? [.otherKey] : []
        }
        if before.isEmpty && now == .control { return [.controlDown] }
        if before == .control && now.isEmpty { return [.controlUp] }
        var result: [ControlTapDetector.Input] = [.otherKey]
        if before.contains(.control) && !now.contains(.control) { result.append(.controlUp) }
        return result
    }

    mutating func reset() {
        held = []
        capsLockOn = false
    }
}

/// The interpreter and the detector together: events in, "that was the second tap" out. Pure, so it is tested without the
/// monitors.
struct ControlTapFeed {
    private var interpreter = ControlFlagsInterpreter()
    private var detector = ControlTapDetector()

    /// A modifier change at the event's own (monotonic) time. True when it completes a double tap.
    mutating func flagsChanged(_ flags: NSEvent.ModifierFlags, at time: TimeInterval) -> Bool {
        var doubleTap = false
        for input in interpreter.inputs(forFlags: flags) where detector.handle(input, at: time) { doubleTap = true }
        return doubleTap
    }

    /// A key press or a click: it ends any tap in progress and any tap waiting for its partner.
    mutating func otherEvent(at time: TimeInterval) -> Bool {
        detector.handle(.otherKey, at: time)
    }

    mutating func reset() {
        interpreter.reset()
        detector = ControlTapDetector()
    }
}

/// Watches the keyboard for a double tap of Control, in every app, and calls `onDoubleTap`.
///
/// IT ONLY LISTENS. The monitors are NSEvent global and local monitors, which cannot consume or change an event: Control and
/// every other key reach the app in front exactly as before.
///
/// WHAT SPOILS A TAP. Any key press and any mouse click (left, right or other) counts as "another key": Ctrl+C and Ctrl+click are
/// shortcuts, and a click or a key typed between two taps means the person was not double-tapping. The modifier rules are in
/// `ControlFlagsInterpreter`. Times come from the event's own `timestamp` (time since boot, monotonic), not the wall clock.
///
/// PERMISSION. Global key events need Input Monitoring. `start` checks it without asking; if it is missing it asks macOS once
/// (the system dialog) per monitor, installs nothing and returns false, so the caller can tell the person.
@MainActor
final class ControlKeyMonitor: ControlTapSource {
    private let onDoubleTap: @MainActor () -> Void
    private var feed = ControlTapFeed()
    private var monitors: [Any] = []
    private var askedForPermission = false

    init(onDoubleTap: @escaping @MainActor () -> Void) {
        self.onDoubleTap = onDoubleTap
    }

    /// True when the monitors are installed (also when they already were).
    func start() -> Bool {
        guard monitors.isEmpty else { return true }
        guard CGPreflightListenEventAccess() else {
            if !askedForPermission {
                askedForPermission = true
                _ = CGRequestListenEventAccess()
            }
            return false
        }
        feed.reset()
        let flags: NSEvent.EventTypeMask = .flagsChanged
        let others: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let handle: (NSEvent) -> Void = { [weak self] event in
            // AppKit delivers monitor callbacks on the main thread.
            MainActor.assumeIsolated { self?.handle(event) }
        }
        for mask in [flags, others] {
            if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handle) { monitors.append(global) }
            let local = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
                handle(event)
                return event
            }
            if let local { monitors.append(local) }
        }
        return !monitors.isEmpty
    }

    func stop() {
        removeMonitors()
        feed.reset()
    }

    private func removeMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
    }

    private func handle(_ event: NSEvent) {
        let fired = event.type == .flagsChanged
            ? feed.flagsChanged(event.modifierFlags, at: event.timestamp)
            : feed.otherEvent(at: event.timestamp)
        if fired { onDoubleTap() }
    }
}
