import Foundation

/// The web browsers App lock can read the open page of, so a locked website is covered in them too (not only in Island's own browser).
/// Island asks the browser itself, through the scripting every one of these offers, which address its front tab is on. A browser that
/// cannot say (Firefox has no such thing) cannot guard a website.
public enum AppLockBrowsers {
    public enum Kind: Equatable, Sendable {
        /// Chrome and every browser built on it: "URL of active tab of front window".
        case chromium
        /// Safari: "URL of current tab of front window".
        case safari
    }

    public struct Browser: Equatable, Sendable {
        public var bundleID: String
        public var name: String
        public var kind: Kind
    }

    public static let supported: [Browser] = [
        Browser(bundleID: "com.brave.Browser", name: "Brave", kind: .chromium),
        Browser(bundleID: "com.brave.Browser.beta", name: "Brave Beta", kind: .chromium),
        Browser(bundleID: "com.brave.Browser.nightly", name: "Brave Nightly", kind: .chromium),
        Browser(bundleID: "com.google.Chrome", name: "Google Chrome", kind: .chromium),
        Browser(bundleID: "com.google.Chrome.beta", name: "Chrome Beta", kind: .chromium),
        Browser(bundleID: "com.google.Chrome.dev", name: "Chrome Dev", kind: .chromium),
        Browser(bundleID: "com.google.Chrome.canary", name: "Chrome Canary", kind: .chromium),
        Browser(bundleID: "org.chromium.Chromium", name: "Chromium", kind: .chromium),
        Browser(bundleID: "com.microsoft.edgemac", name: "Microsoft Edge", kind: .chromium),
        Browser(bundleID: "com.microsoft.edgemac.Beta", name: "Edge Beta", kind: .chromium),
        Browser(bundleID: "com.microsoft.edgemac.Dev", name: "Edge Dev", kind: .chromium),
        Browser(bundleID: "com.microsoft.edgemac.Canary", name: "Edge Canary", kind: .chromium),
        Browser(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi", kind: .chromium),
        Browser(bundleID: "com.operasoftware.Opera", name: "Opera", kind: .chromium),
        Browser(bundleID: "company.thebrowser.Browser", name: "Arc", kind: .chromium),
        Browser(bundleID: "com.apple.Safari", name: "Safari", kind: .safari),
        Browser(bundleID: "com.apple.SafariTechnologyPreview", name: "Safari Technology Preview", kind: .safari),
    ]

    public static func browser(for bundleID: String?) -> Browser? {
        guard let bundleID else { return nil }
        return supported.first { $0.bundleID == bundleID }
    }

    /// The script that answers with the address of the front window's open tab (an empty answer when the browser has no window).
    public static func script(for browser: Browser) -> String {
        let tab = browser.kind == .safari ? "current tab" : "active tab"
        // Asked only of a browser that is running: telling an app that is not running to do something would start it.
        return """
            if application id "\(browser.bundleID)" is not running then return ""
            tell application id "\(browser.bundleID)"
                if (count of windows) is 0 then return ""
                return URL of \(tab) of front window
            end tell
            """
    }

    /// The error number macOS gives when the person has not allowed Island to control the app.
    public static let notAllowedErrorNumber = -1743
}
