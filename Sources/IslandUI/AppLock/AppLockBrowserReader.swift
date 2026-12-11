import Foundation
import IslandCore

/// What a browser said when asked which page its front tab is on.
enum BrowserTabReading: Equatable, Sendable {
    /// The address of the front tab (nil: the browser has no window, or the page has no address).
    case url(URL?)
    /// The person has not allowed Island to control that browser (System Settings, Privacy & Security, Automation).
    case notAllowed
    /// Anything else that went wrong (the browser quit, is busy, or does not answer).
    case failed
}

/// Asks a browser which page its front tab is on. The real one uses the browser's scripting; tests use a stand-in.
protocol BrowserTabReader: Sendable {
    func activeTabURL(of browser: AppLockBrowsers.Browser) async -> BrowserTabReading
}

/// Asks through AppleScript, one question at a time on a queue of its own, so a browser that is slow to answer (or the question
/// macOS asks the person the first time) never holds up Island's window.
final class AppleScriptBrowserTabReader: BrowserTabReader, @unchecked Sendable {
    private let queue = DispatchQueue(label: "island.applock.browser-tabs", qos: .userInitiated)

    func activeTabURL(of browser: AppLockBrowsers.Browser) async -> BrowserTabReading {
        await withCheckedContinuation { continuation in
            queue.async {
                let source = AppLockBrowsers.script(for: browser)
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: .failed)
                    return
                }
                var error: NSDictionary?
                let answer = script.executeAndReturnError(&error)
                if let error {
                    let number = (error[NSAppleScript.errorNumber] as? Int) ?? 0
                    continuation.resume(returning: number == AppLockBrowsers.notAllowedErrorNumber ? .notAllowed : .failed)
                    return
                }
                let text = answer.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                continuation.resume(returning: .url(text.isEmpty ? nil : URL(string: text)))
            }
        }
    }
}
