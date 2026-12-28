import AppKit
import Darwin
import Foundation

/// Opens a new iTerm window in front and types one line into it, through `/usr/bin/osascript`.
///
/// THE LINE TRAVELS AS AN ARGUMENT. The script text is fixed (the call proven in the design's spike); the command is the last
/// argument, after a `--` (the spike's call plus that one token, so a line starting with `-` is not taken for an option), and
/// the script reads it as `item 1 of argv`. It is never part of the script text, never goes through a shell, and
/// so no quote, backtick or `$(...)` in it is ever interpreted by AppleScript.
///
/// THE SUCCESS CHECK. osascript must exit 0 and report at least one iTerm window; otherwise the step is a failure with its
/// reason ("not allowed to send Apple events" is the Automation permission and has its own message). A hung osascript (a
/// permission dialog nobody answers) is killed after `osascriptTimeout`, so it cannot hold the voice controller.
///
/// CANCEL. `run` never starts osascript for a cancelled task and never returns normally after one: the controller dropped the
/// session, so nothing may be typed for it. (A line already typed cannot be taken back; the controller removes its prompt file.)
@MainActor
final class SystemITermLauncher: ITermLaunching {
    typealias RunOSAScript = ([String]) async throws -> (status: Int32, output: String, error: String)

    static let osascriptTimeout: TimeInterval = 15
    /// How often `waitUntilConsumed` looks.
    static let pollInterval: TimeInterval = 0.2
    static let bundleID = "com.googlecode.iterm2"

    /// The script, one `-e` per line, exactly as proven on this Mac. The command follows as the final argument.
    static let scriptArguments: [String] = [
        "on run argv",
        "tell application \"iTerm\"",
        "activate",
        "set w to (create window with default profile)",
        "tell current session of w to write text (item 1 of argv)",
        "return ((count of windows) as text) & \" \" & ((id of w) as text)",
        "end tell",
        "end run",
    ].flatMap { ["-e", $0] }

    private let runOSAScript: RunOSAScript
    private let installed: () -> Bool

    init() {
        runOSAScript = { try await OSAScriptProcess.run($0, timeout: SystemITermLauncher.osascriptTimeout) }
        installed = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: SystemITermLauncher.bundleID) != nil }
    }

    /// For tests: `runOSAScript` replaces the process, `isInstalled` the check for the app.
    init(runOSAScript: @escaping RunOSAScript, isInstalled: @escaping () -> Bool = { true }) {
        self.runOSAScript = runOSAScript
        installed = isInstalled
    }

    var isInstalled: Bool { installed() }

    func run(command: String) async throws {
        try Task.checkCancellation()
        // Without iTerm, `tell application "iTerm"` would make macOS ask the person to locate it and wait for them.
        guard installed() else { throw VoiceFailure.itermMissing }
        let result: (status: Int32, output: String, error: String)
        do {
            // `--` ends osascript's options, so a command that starts with `-` is still an argument (`item 1 of argv`) and is
            // never read as one more option, which would compile it into the script.
            result = try await runOSAScript(Self.scriptArguments + ["--", command])
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as VoiceFailure {
            throw failure
        } catch {
            try Task.checkCancellation()
            throw VoiceFailure.failed(error.localizedDescription)
        }
        // Checked before the result: after a cancel the answer is of no use to anyone.
        try Task.checkCancellation()
        guard result.status == 0 else { throw Self.failure(status: result.status, stderr: result.error) }
        guard let windows = Self.windowCount(inOutput: result.output), windows >= 1 else {
            throw VoiceFailure.failed("iTerm did not report an open window (it said: \(Self.excerpt(result.output))).")
        }
    }

    func waitUntilConsumed(file: URL, timeout: TimeInterval) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while Self.isPresent(file) {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
            let step = min(Self.pollInterval, max(0.01, timeout))
            try? await Task.sleep(for: .seconds(step))
        }
        return true
    }

    // MARK: Pure helpers

    /// The first number of osascript's output ("2 5292" is 2 windows, window id 5292); nil when there is none.
    nonisolated static func windowCount(inOutput output: String) -> Int? {
        output.split(whereSeparator: \.isWhitespace).first.flatMap { Int($0) }
    }

    /// Why osascript failed. The Automation permission has its own failure (and message); the rest carries osascript's words.
    nonisolated static func failure(status: Int32, stderr: String) -> VoiceFailure {
        let lower = stderr.lowercased()
        if lower.contains("not allowed to send apple events") || lower.contains("not authorized to send apple events")
            || lower.contains("-1743") {
            return .automationDenied
        }
        let why = excerpt(stderr)
        return .failed(why.isEmpty ? "osascript stopped with status \(status)." : "osascript failed: \(why)")
    }

    /// Whether the file is still there. `lstat`, so a link left in its place counts as there even if it points nowhere.
    nonisolated static func isPresent(_ file: URL) -> Bool {
        var info = stat()
        return lstat(file.path, &info) == 0
    }

    private nonisolated static func excerpt(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 200 ? String(trimmed.prefix(200)) + "..." : trimmed
    }
}

/// Runs `/usr/bin/osascript` with an argument array (no shell) and gives its status, output and error text.
enum OSAScriptProcess {
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var timedOut = false
        private var cancelled = false

        func set(_ process: Process) -> Bool {
            lock.withLock {
                self.process = process
                return !cancelled
            }
        }

        func terminate(timedOut: Bool = false) {
            // A timeout counts only while the process is still running: one that already finished (and opened the window)
            // must not be reported as a hang because the timer fired a moment later.
            let running = lock.withLock { () -> Process? in
                if timedOut {
                    guard process?.isRunning == true else { return nil }
                    self.timedOut = true
                } else {
                    cancelled = true
                }
                return process
            }
            guard let running, running.isRunning else { return }
            running.terminate()
            // SIGTERM can be ignored by a stuck process; the hard stop follows.
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if running.isRunning { kill(running.processIdentifier, SIGKILL) } }
        }

        var didTimeOut: Bool { lock.withLock { timedOut } }
    }

    static func run(_ arguments: [String], timeout: TimeInterval) async throws -> (status: Int32, output: String, error: String) {
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try execute(arguments, timeout: timeout, box: box) })
                }
            }
        } onCancel: {
            box.terminate()
        }
    }

    private static func execute(_ arguments: [String], timeout: TimeInterval, box: Box) throws -> (status: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw VoiceFailure.failed("osascript could not be started: \(error.localizedDescription)") }
        guard box.set(process) else {
            process.terminate()
            throw CancellationError()
        }
        let killer = DispatchWorkItem { box.terminate(timedOut: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        // Both pipes are drained while the process runs, so a chatty one cannot fill a pipe and stall it.
        let group = DispatchGroup()
        nonisolated(unsafe) var errorData = Data()
        group.enter()
        DispatchQueue.global().async {
            errorData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outputData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        killer.cancel()
        if box.didTimeOut {
            throw VoiceFailure.failed("iTerm did not answer within \(Int(timeout)) seconds, so osascript was stopped.")
        }
        return (process.terminationStatus, String(decoding: outputData, as: UTF8.self), String(decoding: errorData, as: UTF8.self))
    }
}
