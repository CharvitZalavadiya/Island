import Foundation

// The voice assistant's ways out to the Mac: the microphone and speech recognizer, opening apps and pages, and iTerm. Each is a
// small protocol so `VoiceController` can be tried with fakes (CI has no microphone and no iTerm); the system versions live
// next to these.

/// What the speech listener reports while the microphone is on.
enum SpeechEvent: Equatable {
    /// Everything recognised so far in this utterance (the whole text, not only the newest word).
    case partial(String)
    /// The recognizer's last and best text.
    case final(String)
    /// About 1.5 s went by with no new words.
    case silence
    /// Listening cannot go on (permission refused, recognizer missing, ...).
    case failed(VoiceFailure)
}

/// Why a spoken command did not go through. Each case has its own plain message, so the person learns what to do.
enum VoiceFailure: Error, Equatable {
    case microphoneDenied
    case speechDenied
    /// This Mac cannot recognise speech on the Mac itself for the language, and Island never sends the voice elsewhere.
    case onDeviceUnavailable
    case nothingHeard
    case itermMissing
    /// macOS did not let Island control iTerm (Automation permission).
    case automationDenied
    /// No folder is chosen in Settings for new Claude sessions.
    case noFolder
    /// Anything else, already in words for the person.
    case failed(String)

    /// What the banner says.
    var message: String {
        switch self {
        case .microphoneDenied:
            "Island may not use the microphone. Allow it in System Settings › Privacy & Security › Microphone, then try again."
        case .speechDenied:
            "Island may not use speech recognition. Allow it in System Settings › Privacy & Security › Speech Recognition, then try again."
        case .onDeviceUnavailable:
            "This Mac cannot recognise speech in your language on the Mac itself, and Island does not send your voice anywhere else."
        case .nothingHeard:
            "Nothing was heard. Double-tap Control and speak, then pause when you are done."
        case .itermMissing:
            "iTerm is not installed, so nothing was run. Install it from iterm2.com, then try again."
        case .automationDenied:
            "Island may not control iTerm. Allow it in System Settings › Privacy & Security › Automation, then try again."
        case .noFolder:
            "No folder is chosen for new Claude sessions. Choose one in Settings, then try again."
        case .failed(let message):
            message
        }
    }
}

/// The microphone and the speech recognizer. It reports through `onEvent` from `start` until `stop`.
@MainActor
protocol SpeechListening: AnyObject {
    func start(onEvent: @escaping @MainActor (SpeechEvent) -> Void)
    /// Safe to call at any time and more than once; the microphone is off when it returns.
    func stop()
}

/// Opening apps and web pages.
@MainActor
protocol AppOpening: AnyObject {
    /// Opens the installed app that matches the spoken name; false when none does (and nothing was opened).
    func openApp(named: String) -> Bool
    /// Opens the address in the default browser; false when that failed.
    func openURL(_ url: URL) -> Bool
    /// The default browser's name ("Arc", "Safari"), for the banner; nil when unknown.
    var defaultBrowserName: String? { get }
}

/// iTerm, where Claude Code runs where the person can watch it.
@MainActor
protocol ITermLaunching: AnyObject {
    var isInstalled: Bool { get }
    /// Opens a new iTerm window in front and types `command` into it. Returns only once the window is really there; throws a
    /// `VoiceFailure` when it is not (`.automationDenied`, `.itermMissing`, `.failed`).
    func run(command: String) async throws
    /// True once `file` is gone (the shell line read and removed it), false if it is still there after `timeout` seconds.
    func waitUntilConsumed(file: URL, timeout: TimeInterval) async -> Bool
}
