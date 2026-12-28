import Foundation

/// Spots a double tap of the Control key, the gesture that starts the voice assistant. Pure state machine: the
/// caller feeds it Control and other-key events with their times, so it is tested without a keyboard.
///
/// A tap is Control down then up, quickly, with nothing else pressed in between. Control held for Ctrl+C or
/// Ctrl+click, or together with Shift/Option/Command, must never count, or ordinary shortcuts would wake the
/// microphone. The second tap counts only if it ends soon enough after the first.
public struct ControlTapDetector {
    public enum Input: Equatable, Sendable {
        case controlDown
        case controlUp
        /// Any key, or any modifier other than Control alone (the caller maps Ctrl+Shift and friends to this).
        case otherKey
    }

    public let maxGap: TimeInterval
    public let maxPress: TimeInterval
    /// When the Control press in progress began; nil while Control is up.
    private var pressStart: TimeInterval?
    /// Set when another key arrived during the press in progress, so it cannot count as a tap.
    private var pressSpoiled = false
    /// When the last complete tap ended; nil when no tap is waiting for a partner.
    private var lastTapEnd: TimeInterval?

    public init(maxGap: TimeInterval = 0.4, maxPress: TimeInterval = 0.3) {
        self.maxGap = maxGap
        self.maxPress = maxPress
    }

    /// True when this input completes the second tap of a double tap (the detector then starts afresh).
    public mutating func handle(_ input: Input, at time: TimeInterval) -> Bool {
        switch input {
        case .controlDown:
            // Key repeat sends further downs while held: they must not restart the press.
            if pressStart == nil {
                pressStart = time
                pressSpoiled = false
            }
            return false
        case .otherKey:
            pressSpoiled = true
            lastTapEnd = nil
            return false
        case .controlUp:
            guard let start = pressStart else { return false }
            pressStart = nil
            guard !pressSpoiled, time - start <= maxPress else {
                lastTapEnd = nil
                return false
            }
            if let last = lastTapEnd, time - last <= maxGap {
                lastTapEnd = nil
                return true
            }
            lastTapEnd = time
            return false
        }
    }
}
