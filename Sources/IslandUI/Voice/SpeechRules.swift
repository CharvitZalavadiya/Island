import Foundation

// The decisions inside `SystemSpeechListener` that need neither a microphone nor a permission, kept apart so they are tested.

/// Which language the recognizer uses. Speech never leaves the Mac, so only a language the Mac can recognise on its own counts.
enum SpeechLocaleChoice {
    /// The system language if the Mac can recognise it on the Mac itself, else English (India), else English (US), else nil
    /// (the person is told, and nothing is sent anywhere). `supportsOnDevice` answers for one language.
    static func choose(current: Locale, supportsOnDevice: (Locale) -> Bool) -> Locale? {
        var seen: Set<String> = []
        for candidate in [current, Locale(identifier: "en-IN"), Locale(identifier: "en-US")] {
            let key = candidate.identifier.replacingOccurrences(of: "_", with: "-").lowercased()
            guard seen.insert(key).inserted else { continue }
            if supportsOnDevice(candidate) { return candidate }
        }
        return nil
    }
}

/// What a recognizer error means for the person. The recognizer reports silence as an error ("No speech detected",
/// `kAFAssistantErrorDomain` code 1110): that is "nothing heard", with its friendly message, not a failure to show raw.
enum SpeechErrorMapping {
    static func failure(domain: String, code: Int, description: String) -> VoiceFailure {
        if (domain == "kAFAssistantErrorDomain" && code == 1110) || description.lowercased().contains("no speech") {
            return .nothingHeard
        }
        return .failed("Speech recognition stopped: \(description)")
    }
}

/// The timing rules of one listening session, fed by the recognizer's text and clock timers.
///
/// - Every new text is passed on as `.partial`.
/// - `.silence` comes 1.5 s after the newest change, but only once a word was heard (before that the person may still be about
///   to speak).
/// - No word within 8 s of the start is `.failed(.nothingHeard)`, so an accidental double-tap does not keep the microphone on
///   for the controller's 60 s cap.
/// - When the recognizer ends, the last text is `.final`; with no text at all it is `.nothingHeard` (or the given failure).
///
/// After `ended` or `cancel` nothing is emitted and no timer is left, so a late callback cannot reach the controller.
@MainActor
final class SpeechUtteranceTracker {
    static let silenceSeconds: TimeInterval = VoiceController.silenceSeconds
    static let noSpeechSeconds: TimeInterval = 8

    private let schedule: VoiceController.Schedule
    private let emit: @MainActor (SpeechEvent) -> Void
    private var lastText = ""
    private var isFinished = false
    private var cancelSilence: (() -> Void)?
    private var cancelNoSpeech: (() -> Void)?

    init(schedule: @escaping VoiceController.Schedule, emit: @escaping @MainActor (SpeechEvent) -> Void) {
        self.schedule = schedule
        self.emit = emit
    }

    /// Starts a new utterance (and its 8 s wait for a first word).
    func begin() {
        cancel()
        isFinished = false
        lastText = ""
        cancelNoSpeech = schedule(Self.noSpeechSeconds) { [weak self] in
            guard let self, !isFinished, Self.isBlank(lastText) else { return }
            end(with: .failed(.nothingHeard))
        }
    }

    /// The recognizer's whole text so far. Blank text and text that did not change are ignored.
    func recognised(_ text: String) {
        guard !isFinished, !Self.isBlank(text), text != lastText else { return }
        lastText = text
        cancelNoSpeech?()
        cancelNoSpeech = nil
        emit(.partial(text))
        // `emit` may have ended the session (the consumer stopped the listener): then no timer is wanted.
        guard !isFinished else { return }
        cancelSilence?()
        cancelSilence = schedule(Self.silenceSeconds) { [weak self] in
            guard let self, !isFinished else { return }
            cancelSilence = nil
            emit(.silence)
        }
    }

    /// The recognizer is done (its last result, or an error).
    func ended(failure: VoiceFailure? = nil) {
        guard !isFinished else { return }
        end(with: Self.isBlank(lastText) ? .failed(failure ?? .nothingHeard) : .final(lastText))
    }

    /// Stops all timers and silences the tracker; no event follows.
    func cancel() {
        isFinished = true
        cancelSilence?()
        cancelNoSpeech?()
        cancelSilence = nil
        cancelNoSpeech = nil
    }

    private func end(with event: SpeechEvent) {
        cancel()
        emit(event)
    }

    private static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }
}
