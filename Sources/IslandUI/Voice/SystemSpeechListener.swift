import AVFoundation
import Foundation
import Speech

/// The microphone and Apple's speech recognizer, on the Mac only.
///
/// ON-DEVICE ONLY. `requiresOnDeviceRecognition` is always true and the recognizer is picked by `SpeechLocaleChoice` among
/// languages the Mac can recognise itself; if there is none the person is told (`.onDeviceUnavailable`) and nothing is sent to
/// Apple. No audio is written anywhere: buffers go from the engine's tap straight to the recognizer.
///
/// PERMISSIONS. Microphone first, then speech recognition, each asked for once if the person was never asked, and a refusal
/// is reported (`.microphoneDenied`, `.speechDenied`) and not retried.
///
/// THE MICROPHONE IS OFF WHEN `stop()` RETURNS. It stops the engine, removes the tap, ends the request, cancels the task and the
/// timers, and bumps `generation`, so a recognizer callback or an authorisation answer that arrives later is ignored. It is
/// safe to call at any time and more than once. The listener also stops itself after it reports `.silence`, `.final` or
/// `.failed`, as each of those ends listening.
///
/// The timing rules (partials, 1.5 s silence, 8 s with nothing heard, the final text) are in `SpeechUtteranceTracker`.
@MainActor
final class SystemSpeechListener: SpeechListening {
    private let schedule: VoiceController.Schedule
    private var generation = 0
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Kept for the whole session: a recognizer that is released can end its task early.
    private var recognizer: SFSpeechRecognizer?
    private var tracker: SpeechUtteranceTracker?

    init(schedule: @escaping VoiceController.Schedule = { delay, action in VoiceController.systemSchedule(delay, action) }) {
        self.schedule = schedule
    }

    func start(onEvent: @escaping @MainActor (SpeechEvent) -> Void) {
        stop()
        let current = generation
        Task { [weak self] in
            guard let self else { return }
            if let problem = await authorise(generation: current) {
                guard generation == current else { return }
                return onEvent(.failed(problem))
            }
            guard generation == current else { return }
            begin(generation: current, onEvent: onEvent)
        }
    }

    func stop() {
        generation += 1
        tracker?.cancel()
        tracker = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        recognizer = nil
    }

    // MARK: Starting

    private func begin(generation current: Int, onEvent: @escaping @MainActor (SpeechEvent) -> Void) {
        func fail(_ failure: VoiceFailure) {
            stop()
            onEvent(.failed(failure))
        }
        guard let locale = SpeechLocaleChoice.choose(current: .current, supportsOnDevice: { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }),
              let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition
        else { return fail(.onDeviceUnavailable) }
        guard recognizer.isAvailable else { return fail(.failed("Speech recognition is not available right now. Try again in a moment.")) }

        self.recognizer = recognizer
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true

        let engine = AVAudioEngine()
        // No input device (a Mac mini with nothing plugged in) reports a format of zero channels; installing a tap on it would
        // raise an exception that cannot be caught here, so it is checked first.
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            return fail(.failed("No microphone was found. Connect one, or choose an input in System Settings › Sound, then try again."))
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 1_024, format: format, block: Self.tapBlock(feeding: request))
        engine.prepare()
        do { try engine.start() } catch {
            engine.inputNode.removeTap(onBus: 0)
            return fail(.failed("The microphone could not be started: \(error.localizedDescription)"))
        }
        self.engine = engine
        self.request = request

        let tracker = SpeechUtteranceTracker(schedule: schedule) { [weak self] event in
            onEvent(event)
            // Silence, the final text and a failure all end listening: the microphone goes off without waiting for the caller.
            if case .partial = event { return }
            self?.stop()
        }
        self.tracker = tracker
        tracker.begin()

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal == true
            let failure = (error as NSError?).map {
                SpeechErrorMapping.failure(domain: $0.domain, code: $0.code, description: $0.localizedDescription)
            }
            Task { @MainActor [weak self] in
                guard let self, generation == current, let tracker = self.tracker else { return }
                if let text { tracker.recognised(text) }
                if isFinal {
                    tracker.ended()
                } else if let failure {
                    tracker.ended(failure: failure)
                }
            }
        }
    }

    /// Built outside the actor: the engine calls it on its own audio thread.
    private nonisolated static func tapBlock(feeding request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    // MARK: Permissions

    /// The first refusal, or nil when both microphone and speech recognition are allowed. Each is asked once. If the session was
    /// stopped meanwhile it returns nil early, without asking for the speech permission; the caller checks the generation too.
    private func authorise(generation current: Int) async -> VoiceFailure? {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { return .microphoneDenied }
        default: return .microphoneDenied
        }
        // Stopped while the microphone question was open: do not raise the second prompt for a session that is gone.
        guard generation == current else { return nil }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return nil
        case .notDetermined:
            let status = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            return status == .authorized ? nil : .speechDenied
        default: return .speechDenied
        }
    }
}
