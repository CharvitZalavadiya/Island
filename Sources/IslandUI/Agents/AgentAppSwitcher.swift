import AppKit

/// What the Agents feature asks of the Mac about other apps: which one is in front (a finished turn is not announced while
/// the person is already in that session's terminal), and bringing a session's terminal or editor forward.
@MainActor
protocol AgentAppSwitching: AnyObject {
    var frontmostBundleID: String? { get }
    /// Shows the app if it was hidden and brings it to the front. False when no such app is running.
    func bringToFront(bundleID: String) -> Bool
}

@MainActor
final class SystemAgentAppSwitcher: AgentAppSwitching {
    var frontmostBundleID: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    func bringToFront(bundleID: String) -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first(where: { !$0.isTerminated })
        else { return false }
        app.unhide()
        // The same call App lock uses: Island is an accessory app, and this is the one that reliably hands the front over.
        _ = app.activate(from: NSRunningApplication.current, options: [])
        return true
    }
}
