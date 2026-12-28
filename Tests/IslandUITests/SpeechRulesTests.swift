import Foundation
import Testing
@testable import IslandUI

// The pure rules inside `SystemSpeechListener`: which language to use, and when silence or "nothing heard" is reported. The
// listener itself needs a microphone and speech permission, so these are the parts that can be checked without them.

// MARK: Locale choice

private func onDevice(_ identifiers: Set<String>) -> (Locale) -> Bool {
    { identifiers.contains($0.identifier.replacingOccurrences(of: "_", with: "-")) }
}

@Test func theSystemLanguageWinsWhenItWorksOnTheMac() {
    let chosen = SpeechLocaleChoice.choose(current: Locale(identifier: "en_US"), supportsOnDevice: onDevice(["en-US", "en-IN"]))
    #expect(chosen?.identifier.replacingOccurrences(of: "_", with: "-") == "en-US")
}

@Test func englishIndiaIsTheFirstFallbackThenEnglishUS() {
    let id = { (locale: Locale?) in locale?.identifier.replacingOccurrences(of: "_", with: "-") }
    #expect(id(SpeechLocaleChoice.choose(current: Locale(identifier: "hi_IN"), supportsOnDevice: onDevice(["en-IN", "en-US"]))) == "en-IN")
    #expect(id(SpeechLocaleChoice.choose(current: Locale(identifier: "en_GB"), supportsOnDevice: onDevice(["en-US"]))) == "en-US")
    #expect(id(SpeechLocaleChoice.choose(current: Locale(identifier: "de_DE"), supportsOnDevice: onDevice(["en-US", "en-IN"]))) == "en-IN")
}

@Test func noOnDeviceLanguageMeansNoChoice() {
    #expect(SpeechLocaleChoice.choose(current: Locale(identifier: "hi_IN"), supportsOnDevice: onDevice([])) == nil)
    // Another language that works on the Mac is not used behind the person's back.
    #expect(SpeechLocaleChoice.choose(current: Locale(identifier: "hi_IN"), supportsOnDevice: onDevice(["fr-FR"])) == nil)
}

@Test func eachCandidateIsAskedOnlyOnceAndInOrder() {
    var asked: [String] = []
    _ = SpeechLocaleChoice.choose(current: Locale(identifier: "en_IN")) { locale in
        asked.append(locale.identifier.replacingOccurrences(of: "_", with: "-"))
        return false
    }
    #expect(asked == ["en-IN", "en-US"])
}

// MARK: Silence and "nothing heard"

/// A clock the test moves by hand; timers fire in time order as it advances.
@MainActor
private final class ManualClock {
    private struct Timer { let id: Int; let due: TimeInterval; let action: @MainActor () -> Void }
    private var timers: [Timer] = []
    private var nextID = 0
    private(set) var now: TimeInterval = 0

    var schedule: VoiceController.Schedule {
        { [self] delay, action in
            nextID += 1
            let id = nextID
            timers.append(Timer(id: id, due: now + delay, action: action))
            return { [self] in timers.removeAll { $0.id == id } }
        }
    }

    var pending: Int { timers.count }

    func advance(by seconds: TimeInterval) {
        let target = now + seconds
        while let next = timers.filter({ $0.due <= target }).min(by: { $0.due < $1.due }) {
            timers.removeAll { $0.id == next.id }
            now = next.due
            next.action()
        }
        now = target
    }
}

@MainActor
private final class Rig {
    let clock = ManualClock()
    var events: [SpeechEvent] = []
    let tracker: SpeechUtteranceTracker

    init() {
        let clock = clock
        var sink: ((SpeechEvent) -> Void)?
        tracker = SpeechUtteranceTracker(schedule: clock.schedule) { sink?($0) }
        sink = { [weak self] in self?.events.append($0) }
        tracker.begin()
    }
}

@MainActor
@Test func thePinnedTimingsAreOnePointFiveAndEightSeconds() {
    #expect(SpeechUtteranceTracker.silenceSeconds == 1.5)
    #expect(SpeechUtteranceTracker.noSpeechSeconds == 8)
}

@MainActor
@Test func changedTextIsPassedOnAndUnchangedTextIsNot() {
    let rig = Rig()
    rig.tracker.recognised("open")
    rig.tracker.recognised("open")
    rig.tracker.recognised("open safari")
    #expect(rig.events == [.partial("open"), .partial("open safari")])
}

@MainActor
@Test func silenceComesOnePointFiveSecondsAfterTheNewestWordOnlyOnce() {
    let rig = Rig()
    rig.tracker.recognised("open")
    rig.clock.advance(by: 1.4)
    #expect(rig.events == [.partial("open")])
    rig.tracker.recognised("open safari")           // a new word restarts the 1.5 s
    rig.clock.advance(by: 1.4)
    #expect(rig.events == [.partial("open"), .partial("open safari")])
    rig.clock.advance(by: 0.2)
    #expect(rig.events == [.partial("open"), .partial("open safari"), .silence])
    rig.clock.advance(by: 30)
    #expect(rig.events.filter { $0 == .silence }.count == 1)
}

@MainActor
@Test func noSilenceIsReportedBeforeTheFirstWord() {
    let rig = Rig()
    rig.clock.advance(by: 7.9)
    #expect(rig.events.isEmpty)
    rig.tracker.recognised("   ")                    // blank text is not a word
    rig.clock.advance(by: 0.05)
    #expect(rig.events.isEmpty)
}

@MainActor
@Test func nothingHeardIsReportedEightSecondsAfterStart() {
    let rig = Rig()
    rig.clock.advance(by: 7.9)
    #expect(rig.events.isEmpty)
    rig.clock.advance(by: 0.2)
    #expect(rig.events == [.failed(.nothingHeard)])
    rig.clock.advance(by: 60)
    #expect(rig.events == [.failed(.nothingHeard)])
    #expect(rig.clock.pending == 0)
}

@MainActor
@Test func blankTextDoesNotStopTheNothingHeardTimer() {
    let rig = Rig()
    rig.tracker.recognised("")
    rig.tracker.recognised("  \n")
    rig.clock.advance(by: 8.1)
    #expect(rig.events == [.failed(.nothingHeard)])
}

@MainActor
@Test func aWordBeforeEightSecondsCancelsNothingHeard() {
    let rig = Rig()
    rig.clock.advance(by: 7.5)
    rig.tracker.recognised("hello")
    rig.clock.advance(by: 10)
    #expect(rig.events == [.partial("hello"), .silence])
}

@MainActor
@Test func endingWithTextGivesTheLastTextAsFinalAndStopsTheTimers() {
    let rig = Rig()
    rig.tracker.recognised("open")
    rig.tracker.recognised("open safari")
    rig.tracker.ended()
    #expect(rig.events == [.partial("open"), .partial("open safari"), .final("open safari")])
    #expect(rig.clock.pending == 0)
    rig.tracker.recognised("late word")
    rig.tracker.ended()
    rig.clock.advance(by: 60)
    #expect(rig.events.count == 3)
}

@MainActor
@Test func endingWithoutTextIsNothingHeardOrTheGivenFailure() {
    let quiet = Rig()
    quiet.tracker.ended()
    #expect(quiet.events == [.failed(.nothingHeard)])

    let broken = Rig()
    broken.tracker.ended(failure: .failed("recognizer stopped"))
    #expect(broken.events == [.failed(.failed("recognizer stopped"))])

    // A failure after words were heard does not throw the words away.
    let late = Rig()
    late.tracker.recognised("open notes")
    late.tracker.ended(failure: .failed("x"))
    #expect(late.events == [.partial("open notes"), .final("open notes")])
}

@MainActor
@Test func cancelSilencesEverythingAndLeavesNoTimer() {
    let rig = Rig()
    rig.tracker.recognised("open")
    rig.tracker.cancel()
    #expect(rig.clock.pending == 0)
    rig.tracker.recognised("more")
    rig.tracker.ended()
    rig.clock.advance(by: 60)
    #expect(rig.events == [.partial("open")])
    rig.tracker.cancel()                             // idempotent
}

@MainActor
@Test func beginStartsAFreshUtterance() {
    let rig = Rig()
    rig.tracker.recognised("first")
    rig.tracker.ended()
    rig.events.removeAll()
    rig.tracker.begin()
    rig.tracker.recognised("first")                  // same text as before the restart still counts as new
    rig.clock.advance(by: 2)
    #expect(rig.events == [.partial("first"), .silence])
}

// MARK: Recognizer errors

@Test func theRecognizersNoSpeechErrorIsNothingHeard() {
    #expect(SpeechErrorMapping.failure(domain: "kAFAssistantErrorDomain", code: 1110, description: "The operation couldn't be completed.") == .nothingHeard)
    #expect(SpeechErrorMapping.failure(domain: "x", code: 1, description: "No speech detected") == .nothingHeard)
    #expect(SpeechErrorMapping.failure(domain: "x", code: 1, description: "no Speech was found") == .nothingHeard)
}

@Test func otherRecognizerErrorsKeepTheirWords() {
    #expect(SpeechErrorMapping.failure(domain: "kAFAssistantErrorDomain", code: 203, description: "Retry")
        == .failed("Speech recognition stopped: Retry"))
    // Other 1110-like codes in another domain are not silence.
    #expect(SpeechErrorMapping.failure(domain: "NSCocoaErrorDomain", code: 1110, description: "Disk full")
        == .failed("Speech recognition stopped: Disk full"))
}

@MainActor
@Test func aNoSpeechErrorEndingTheRecognizerShowsTheFriendlyFailure() {
    let rig = Rig()
    rig.tracker.ended(failure: SpeechErrorMapping.failure(domain: "kAFAssistantErrorDomain", code: 1110, description: "No speech detected"))
    #expect(rig.events == [.failed(.nothingHeard)])
}
