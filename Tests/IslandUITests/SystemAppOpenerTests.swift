import Foundation
import Testing
@testable import IslandUI

// `SystemAppOpener` against a temp folder of fake `.app` directories. The closures stand in for NSWorkspace, so no app is
// ever launched and nothing here needs a permission.

@MainActor
private final class Harness {
    let root: URL
    let secondRoot: URL
    private(set) var opened: [URL] = []
    private(set) var pages: [URL] = []

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("island-opener-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("Applications", isDirectory: true)
        secondRoot = base.appendingPathComponent("Utilities", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

    func install(_ names: [String], in folder: URL? = nil) throws {
        for name in names {
            try FileManager.default.createDirectory(at: (folder ?? root).appendingPathComponent("\(name).app", isDirectory: true),
                                                    withIntermediateDirectories: true)
        }
    }

    func opener(openResult: Bool = true) -> SystemAppOpener {
        SystemAppOpener(searchFolders: [root, secondRoot], open: { [self] url in opened.append(url); return openResult },
                        openURL: { [self] url in pages.append(url); return true }, defaultBrowser: { nil })
    }

    func noteURL(_ url: URL) { pages.append(url) }

    var openedNames: [String] { opened.map { $0.deletingPathExtension().lastPathComponent } }
}

@MainActor
@Test func matchesIgnoringCaseAndSpaces() throws {
    let h = try Harness()
    try h.install(["Visual Studio Code", "Safari"])
    let opener = h.opener()
    #expect(opener.openApp(named: "visual studio code"))
    #expect(opener.openApp(named: "VisualStudioCode"))
    #expect(opener.openApp(named: "SAFARI"))
    #expect(h.openedNames == ["Visual Studio Code", "Visual Studio Code", "Safari"])
}

@MainActor
@Test func exactBeatsPrefix() throws {
    // Two arrangements where a "first match wins" rule would open the wrong app:
    // (1) the prefix hits are in the first folder, the exact name in the second;
    // (2) one folder where a prefix hit sorts BEFORE the exact name ("No tes Alpha" is "notesalpha" once spaces are ignored,
    //     and a space sorts before "t").
    let h = try Harness()
    try h.install(["Notes Plus", "Notes Pro Max"], in: h.root)
    try h.install(["Notes"], in: h.secondRoot)
    #expect(h.opener().openApp(named: "notes"))
    #expect(h.openedNames == ["Notes"])
    #expect(h.opened.last?.deletingLastPathComponent().standardizedFileURL == h.secondRoot.standardizedFileURL)

    let h2 = try Harness()
    try h2.install(["No tes Alpha", "Notes"])
    #expect(h2.opener().openApp(named: "Notes"))
    #expect(h2.openedNames == ["Notes"])
}

@MainActor
@Test func aPrefixMatchesWhenThereIsNoExactName() throws {
    let h = try Harness()
    try h.install(["Visual Studio Code", "Visual Studio Code - Insiders"])
    let opener = h.opener()
    #expect(opener.openApp(named: "visual studio"))
    #expect(h.openedNames == ["Visual Studio Code"])   // the shortest prefix match, not an arbitrary one
}

@MainActor
@Test func aNameShorterThanThreeLettersMatchesOnlyAnAppCalledExactlyThat() throws {
    let h = try Harness()
    try h.install(["Safari", "Slack", "Xcode", "Arc", "QQ"])
    let opener = h.opener()
    // "open a", "open s", "open x", a misheard letter or two: no app, so the request goes to Claude.
    for spoken in ["a", "s", "x", "sa", "S a", "xc", "q"] {
        #expect(!opener.openApp(named: spoken), "\(spoken.debugDescription) opened an app")
    }
    #expect(h.opened.isEmpty)
    // An app whose whole name is that short still opens by its exact name.
    #expect(opener.openApp(named: "qq") && opener.openApp(named: "ARC"))
    #expect(h.openedNames == ["QQ", "Arc"])
    // From three letters a start of the name is enough again.
    #expect(opener.openApp(named: "saf") && opener.openApp(named: "x co"))
    #expect(h.openedNames == ["QQ", "Arc", "Safari", "Xcode"])
    #expect(SystemAppOpener.shortestPrefix == 3)
}

@MainActor
@Test func theFirstFolderWinsAndLaterFoldersAreSearchedToo() throws {
    let h = try Harness()
    try h.install(["Terminal"], in: h.root)
    try h.install(["Terminal", "Activity Monitor"], in: h.secondRoot)
    let opener = h.opener()
    #expect(opener.openApp(named: "terminal"))
    #expect(h.opened.last?.deletingLastPathComponent().standardizedFileURL == h.root.standardizedFileURL)
    #expect(opener.openApp(named: "activity monitor"))
    #expect(h.opened.last?.deletingLastPathComponent().standardizedFileURL == h.secondRoot.standardizedFileURL)
}

@MainActor
@Test func noMatchReturnsFalseAndOpensNothing() throws {
    let h = try Harness()
    try h.install(["Safari", "Notes"])
    // A plain folder and a file whose name matches are not apps.
    try FileManager.default.createDirectory(at: h.root.appendingPathComponent("Music", isDirectory: true), withIntermediateDirectories: true)
    try Data().write(to: h.root.appendingPathComponent("Spotify.txt"))
    let opener = h.opener()
    for spoken in ["spotify", "music", "", "   ", "safar i x"] { #expect(opener.openApp(named: spoken) == false) }
    #expect(h.opened.isEmpty)
}

@MainActor
@Test func aMissingSearchFolderIsSkippedNotAnError() throws {
    let h = try Harness()
    try h.install(["Safari"])
    let opener = SystemAppOpener(searchFolders: [h.root.appendingPathComponent("nope"), h.root], open: { _ in true },
                                 openURL: { _ in true }, defaultBrowser: { nil })
    #expect(opener.openApp(named: "safari"))
}

@MainActor
@Test func falseIsReturnedWhenTheSystemFailsToOpenTheApp() throws {
    let h = try Harness()
    try h.install(["Safari"])
    #expect(h.opener(openResult: false).openApp(named: "safari") == false)
}

@MainActor
@Test func theDefaultSearchFoldersAreTheFourTheSpecNames() {
    let paths = SystemAppOpener.defaultSearchFolders.map(\.path)
    #expect(paths == ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                      NSHomeDirectory() + "/Applications"])
}

@MainActor
@Test func openURLAndTheBrowserNameGoThroughTheInjectedClosures() throws {
    let h = try Harness()
    let opener = SystemAppOpener(searchFolders: [], open: { _ in false }, openURL: { [h] url in h.noteURL(url); return true },
                                 defaultBrowser: { "Arc" })
    #expect(opener.openURL(URL(string: "https://example.com")!))
    #expect(h.pages == [URL(string: "https://example.com")!])
    #expect(opener.defaultBrowserName == "Arc")
}

@Test func anAppsDisplayNameFallsBackToItsFileName() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("island-name-\(UUID().uuidString)", isDirectory: true)
    let app = dir.appendingPathComponent("Plain Thing.app", isDirectory: true)
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(SystemAppOpener.displayName(ofAppAt: app) == "Plain Thing")
}
