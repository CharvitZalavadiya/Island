import AppKit

/// Opens apps by their spoken name and pages in the default browser, for the voice assistant's quick lane.
///
/// The system calls (`NSWorkspace`) sit behind closures so tests use a temp folder of fake `.app` folders and open nothing.
@MainActor
final class SystemAppOpener: AppOpening {
    /// Where apps are looked for, in order: the first folder with a match wins.
    nonisolated static var defaultSearchFolders: [URL] {
        ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private let searchFolders: [URL]
    private let open: (URL) -> Bool
    private let openPage: (URL) -> Bool
    private let browser: () -> String?

    init() {
        searchFolders = Self.defaultSearchFolders
        open = { NSWorkspace.shared.open($0) }
        openPage = { NSWorkspace.shared.open($0) }
        browser = {
            NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://")!).map(SystemAppOpener.displayName(ofAppAt:))
        }
    }

    /// For tests: `open` takes the app's folder, `openURL` the page, `defaultBrowser` gives its name.
    init(searchFolders: [URL], open: @escaping (URL) -> Bool, openURL: @escaping (URL) -> Bool = { _ in false },
         defaultBrowser: @escaping () -> String? = { nil }) {
        self.searchFolders = searchFolders
        self.open = open
        openPage = openURL
        browser = defaultBrowser
    }

    var defaultBrowserName: String? { browser() }

    func openURL(_ url: URL) -> Bool { openPage(url) }

    func openApp(named name: String) -> Bool {
        guard let app = Self.findApp(named: name, in: searchFolders) else { return false }
        return open(app)
    }

    // MARK: Matching

    /// Lowercase with every space and other whitespace removed, so "Visual Studio Code", "visual studio code" and
    /// "visualstudiocode" are the same name.
    nonisolated static func normalized(_ name: String) -> String {
        String(name.lowercased().filter { !$0.isWhitespace })
    }

    /// The fewest letters (spaces left out) a spoken name needs before it may match the start of an app's name. A shorter
    /// name ("open a", "open s", a misheard letter) matches only an app called exactly that, else nothing, and the request goes
    /// to Claude instead of opening whatever app happens to start with that letter.
    nonisolated static let shortestPrefix = 3

    /// An app whose name equals the spoken one (ignoring case and spaces), whatever its length (an app really called "QQ"
    /// opens); else, from `shortestPrefix` letters, one whose name starts with it, the shortest such name first, so "visual
    /// studio" gives "Visual Studio Code" and not "Visual Studio Code - Insiders". Folders are searched in order, so a copy in
    /// `/Applications` beats the same name in `~/Applications`.
    nonisolated static func findApp(named spoken: String, in folders: [URL]) -> URL? {
        let wanted = normalized(spoken)
        guard !wanted.isEmpty else { return nil }
        let prefixAllowed = wanted.count >= shortestPrefix
        var prefixMatches: [(name: String, url: URL)] = []
        for folder in folders {
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            let apps = entries.filter { $0.pathExtension.lowercased() == "app" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for app in apps {
                let name = normalized(app.deletingPathExtension().lastPathComponent)
                if name == wanted { return app }
                if prefixAllowed, name.hasPrefix(wanted) { prefixMatches.append((name, app)) }
            }
        }
        // `min` keeps the first of equals, which is the earliest folder.
        return prefixMatches.min { $0.name.count < $1.name.count }?.url
    }

    /// The name people see ("Safari", "Arc"): the bundle's display name, else its name, else the folder's name.
    nonisolated static func displayName(ofAppAt url: URL) -> String {
        let info = Bundle(url: url)?.infoDictionary
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = info?[key] as? String, !name.isEmpty { return name }
        }
        return url.deletingPathExtension().lastPathComponent
    }
}
