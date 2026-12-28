import Foundation
import Testing
import IslandCore
@testable import IslandUI

// `SystemITermLauncher` with the `osascript` call replaced by a closure: no iTerm, no Apple events, no permission prompt.

private typealias Output = (status: Int32, output: String, error: String)

/// Records every argument list the launcher would have handed to osascript.
@MainActor
private final class Recorder {
    private(set) var calls: [[String]] = []
    var result: Output = (0, "2 5292\n", "")

    func launcher(isInstalled: Bool = true) -> SystemITermLauncher {
        SystemITermLauncher(runOSAScript: { [self] arguments in
            await MainActor.run { calls.append(arguments) }
            return await MainActor.run { result }
        }, isInstalled: { isInstalled })
    }
}

private let command = "cd '/tmp/x' && claude -- \"$(cat '/tmp/p')\" ; echo \"hi\" `id` $(id)"

@MainActor
@Test func passesTheCommandAsAnArgumentNotInTheScript() async throws {
    let recorder = Recorder()
    try await recorder.launcher().run(command: command)
    let arguments = try #require(recorder.calls.first)
    #expect(recorder.calls.count == 1)
    #expect(Array(arguments.suffix(2)) == ["--", command])
    // Every earlier argument is `-e` or a script line, and none of them holds the command or any part of it.
    let script = arguments.dropLast(2)
    #expect(script.allSatisfy { !$0.contains("claude") && !$0.contains("/tmp") && !$0.contains("$(") })
    // The exact call proven in the spike.
    #expect(Array(script) == [
        "-e", "on run argv", "-e", "tell application \"iTerm\"", "-e", "activate",
        "-e", "set w to (create window with default profile)",
        "-e", "tell current session of w to write text (item 1 of argv)",
        "-e", "return ((count of windows) as text) & \" \" & ((id of w) as text)",
        "-e", "end tell", "-e", "end run",
    ])
}

@MainActor
@Test func aCommandStartingWithADashStillComesAfterDoubleDash() async throws {
    // osascript reads options with getopt: without `--` a last argument like `-e...` would be one more script line.
    for dashed in ["-ereturn \"INJECTED\"", "--help", "-", "--"] {
        let recorder = Recorder()
        try await recorder.launcher().run(command: dashed)
        let arguments = try #require(recorder.calls.first)
        #expect(Array(arguments.suffix(2)) == ["--", dashed])
    }
}

@Test func theRealOsascriptTakesADashLeadingArgumentAsArgvNotAsScript() async throws {
    // Same script shape as the launcher's `item 1 of argv`, but app-free (it only returns the argument), so no permission.
    let args = ["-e", "on run argv", "-e", "return \"argv=\" & (item 1 of argv)", "-e", "end run"]
    let injected = "-ereturn \"INJECTED\""
    let result = try await OSAScriptProcess.run(args + ["--", injected], timeout: 10)
    #expect(result.status == 0)
    #expect(result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "argv=" + injected)
}

@MainActor
@Test func nonZeroStatusIsAFailure() async {
    let recorder = Recorder()
    recorder.result = (1, "", "execution error: Something broke (-2700)")
    await #expect(throws: VoiceFailure.self) { try await recorder.launcher().run(command: command) }
    do {
        try await recorder.launcher().run(command: command)
        Issue.record("expected a failure")
    } catch let failure as VoiceFailure {
        guard case .failed(let why) = failure else { Issue.record("expected .failed, got \(failure)"); return }
        #expect(why.contains("Something broke"))
    } catch {
        Issue.record("expected a VoiceFailure, got \(error)")
    }
}

@MainActor
@Test func anAutomationErrorMapsToAutomationDenied() async {
    let messages = [
        "execution error: Not authorized to send Apple events to iTerm. (-1743)",
        "iTerm got an error: Island is not allowed to send Apple events to iTerm.",
        "something (-1743) something",
        "NOT AUTHORIZED TO SEND APPLE EVENTS",
    ]
    for message in messages {
        let recorder = Recorder()
        recorder.result = (1, "", message)
        do {
            try await recorder.launcher().run(command: command)
            Issue.record("expected a failure for: \(message)")
        } catch let failure as VoiceFailure {
            #expect(failure == .automationDenied, "message: \(message)")
        } catch {
            Issue.record("expected a VoiceFailure, got \(error)")
        }
    }
}

@MainActor
@Test func zeroWindowsIsAFailure() async {
    for output in ["0 0\n", "", "garbage", "  \n"] {
        let recorder = Recorder()
        recorder.result = (0, output, "")
        do {
            try await recorder.launcher().run(command: command)
            Issue.record("expected a failure for output: \(output.debugDescription)")
        } catch let failure as VoiceFailure {
            guard case .failed = failure else { Issue.record("expected .failed, got \(failure)"); continue }
        } catch {
            Issue.record("expected a VoiceFailure, got \(error)")
        }
    }
}

@MainActor
@Test func aWindowCountOfOneOrMoreIsSuccess() async throws {
    for output in ["1 7", "2 5292\n", "  3   9  "] {
        let recorder = Recorder()
        recorder.result = (0, output, "")
        try await recorder.launcher().run(command: command)
    }
}

@Test func theFirstNumberOfTheOutputIsTheWindowCount() {
    #expect(SystemITermLauncher.windowCount(inOutput: "2 5292\n") == 2)
    #expect(SystemITermLauncher.windowCount(inOutput: "  12 4") == 12)
    #expect(SystemITermLauncher.windowCount(inOutput: "0 0") == 0)
    #expect(SystemITermLauncher.windowCount(inOutput: "") == nil)
    #expect(SystemITermLauncher.windowCount(inOutput: "x 5") == nil)
    #expect(SystemITermLauncher.windowCount(inOutput: "-1 5") == -1)
}

@MainActor
@Test func iTermMissingIsReportedWithoutRunningAnything() async {
    let recorder = Recorder()
    do {
        try await recorder.launcher(isInstalled: false).run(command: command)
        Issue.record("expected a failure")
    } catch let failure as VoiceFailure {
        #expect(failure == .itermMissing)
    } catch {
        Issue.record("expected a VoiceFailure, got \(error)")
    }
    #expect(recorder.calls.isEmpty)
}

@MainActor
@Test func aCancelledTaskNeverTypesTheLine() async {
    let recorder = Recorder()
    let launcher = recorder.launcher()
    let task = Task { @MainActor in
        while !Task.isCancelled { await Task.yield() }
        try await launcher.run(command: command)
    }
    task.cancel()
    do {
        try await task.value
        Issue.record("expected the run to stop")
    } catch is CancellationError {
    } catch {
        Issue.record("expected a CancellationError, got \(error)")
    }
    #expect(recorder.calls.isEmpty)
}

@MainActor
@Test func aCancelWhileOsascriptRunsIsNotReportedAsSuccess() async {
    let launcher = SystemITermLauncher(runOSAScript: { _ in
        // osascript finishes fine, but only after the caller was cancelled (the window is open; the controller moved on).
        // `try?`: the closure returns normally after the cancel, so only the launcher's own post-run check can stop the success.
        while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        return (0, "1 5", "")
    }, isInstalled: { true })
    let task = Task { @MainActor in try await launcher.run(command: command) }
    try? await Task.sleep(for: .milliseconds(30))
    task.cancel()
    do {
        try await task.value
        Issue.record("a cancelled run must not return normally")
    } catch is CancellationError {
    } catch {
        Issue.record("expected a CancellationError, got \(error)")
    }
}

@MainActor
@Test func waitUntilConsumedReturnsTrueWhenTheFileGoesAndFalseOnTimeout() async throws {
    let launcher = SystemITermLauncher(runOSAScript: { _ in (0, "1 1", "") }, isInstalled: { true })
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("island-wait-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Already gone: true at once.
    #expect(await launcher.waitUntilConsumed(file: dir.appendingPathComponent("never-there"), timeout: 5))

    // Goes away while it waits.
    let goes = dir.appendingPathComponent("goes")
    try Data("x".utf8).write(to: goes)
    Task.detached { try? await Task.sleep(for: .milliseconds(300)); try? FileManager.default.removeItem(at: goes) }
    #expect(await launcher.waitUntilConsumed(file: goes, timeout: 60))

    // Stays: false after the timeout, not before.
    let stays = dir.appendingPathComponent("stays")
    try Data("x".utf8).write(to: stays)
    let begin = ContinuousClock.now
    #expect(await launcher.waitUntilConsumed(file: stays, timeout: 0.5) == false)
    #expect(ContinuousClock.now - begin >= .milliseconds(450))
}

@MainActor
@Test func waitUntilConsumedReturnsPromptlyWhenCancelled() async throws {
    let launcher = SystemITermLauncher(runOSAScript: { _ in (0, "1 1", "") }, isInstalled: { true })
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("island-wait-\(UUID().uuidString)")
    try Data("x".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    // A very long timeout, so only the cancel can end the wait. (The bound is loose: the main actor is shared with other tests.)
    let task = Task { @MainActor in await launcher.waitUntilConsumed(file: file, timeout: 600) }
    try await Task.sleep(for: .milliseconds(100))
    let start = ContinuousClock.now
    task.cancel()
    let consumed = await task.value
    #expect(consumed == false)
    #expect(ContinuousClock.now - start < .seconds(120))
}

@Test func aDanglingLinkCountsAsStillThere() throws {
    // The shell line removes the prompt file; a link put in its place is not "consumed" just because it points nowhere.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("island-link-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let link = dir.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir.appendingPathComponent("nowhere"))
    #expect(SystemITermLauncher.isPresent(link))
    #expect(!SystemITermLauncher.isPresent(dir.appendingPathComponent("absent")))
}

// MARK: The real osascript process, with scripts that touch no app (so no Automation permission is involved)

@Test func theProcessRunnerReturnsStatusOutputAndErrorText() async throws {
    let ok = try await OSAScriptProcess.run(["-e", "on run argv", "-e", "return (item 1 of argv) & \" 2\"", "-e", "end run", "1"], timeout: 10)
    #expect(ok.status == 0)
    #expect(ok.output.trimmingCharacters(in: .whitespacesAndNewlines) == "1 2")
    let bad = try await OSAScriptProcess.run(["-e", "error \"boom\" number 42"], timeout: 10)
    #expect(bad.status != 0)
    #expect(bad.error.contains("boom"))
}

@Test func theProcessRunnerKillsAHungScriptAfterTheTimeout() async {
    let start = ContinuousClock.now
    do {
        _ = try await OSAScriptProcess.run(["-e", "delay 30"], timeout: 1)
        Issue.record("expected a timeout failure")
    } catch let failure as VoiceFailure {
        guard case .failed(let why) = failure else { Issue.record("expected .failed"); return }
        #expect(why.contains("1 seconds"))
    } catch {
        Issue.record("expected a VoiceFailure, got \(error)")
    }
    #expect(ContinuousClock.now - start < .seconds(10))
}

@Test func theProcessRunnerStopsTheScriptWhenTheTaskIsCancelled() async {
    let task = Task { try await OSAScriptProcess.run(["-e", "delay 30"], timeout: 60) }
    try? await Task.sleep(for: .milliseconds(300))
    let start = ContinuousClock.now
    task.cancel()
    _ = try? await task.value
    #expect(ContinuousClock.now - start < .seconds(10))
}

@Test func aTimeoutIsNotRecordedForAProcessThatAlreadyFinished() throws {
    // `/usr/bin/true` is done before the "timer" fires: the window may be open, so it must not be reported as a hang.
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try process.run()
    process.waitUntilExit()
    let finished = OSAScriptProcess.Box()
    #expect(finished.set(process))
    finished.terminate(timedOut: true)
    #expect(finished.didTimeOut == false)

    // A process still running when the timer fires is a timeout.
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["30"]
    try sleeper.run()
    let running = OSAScriptProcess.Box()
    #expect(running.set(sleeper))
    running.terminate(timedOut: true)
    sleeper.waitUntilExit()
    #expect(running.didTimeOut)
}
