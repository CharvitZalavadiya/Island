import Darwin
import Foundation
import Testing
@testable import IslandCore

// Which terminal or editor an agent runs in: found by walking up from the helper through its parent processes to the first one
// that lives inside an app. Most tests use a fake process table; one looks at the real table, through the test process itself.

// MARK: Helpers

/// A fake process table: each process has a parent and, maybe, an executable path. Notes which processes were asked about.
private final class FakeTable: @unchecked Sendable {
    private let lock = NSLock()
    private let parents: [Int32: Int32]
    private let paths: [Int32: String]
    private var parentAsks: [Int32] = []
    private var pathAsks: [Int32] = []

    init(parents: [Int32: Int32], paths: [Int32: String]) {
        self.parents = parents
        self.paths = paths
    }

    var parentQuestions: [Int32] { lock.withLock { parentAsks } }
    var pathQuestions: [Int32] { lock.withLock { pathAsks } }

    var table: ProcessTable {
        ProcessTable(
            parent: { [self] pid in lock.withLock { parentAsks.append(pid) }; return parents[pid] },
            executablePath: { [self] pid in lock.withLock { pathAsks.append(pid) }; return paths[pid] }
        )
    }
}

/// The bundle ids of a few apps, as `Bundle(path:)` would say them. The paths asked about are noted.
private final class FakeApps: @unchecked Sendable {
    private let lock = NSLock()
    private let ids: [String: String]
    private var asked: [String] = []

    init(_ ids: [String: String]) { self.ids = ids }

    var questions: [String] { lock.withLock { asked } }

    func bundleID(_ appPath: String) -> String? {
        lock.withLock { asked.append(appPath) }
        return ids[appPath]
    }
}

private let terminalApp = "/System/Applications/Utilities/Terminal.app"
private let vsCodeApp = "/Applications/Visual Studio Code.app"
private let apps = [
    terminalApp: "com.apple.Terminal",
    vsCodeApp: "com.microsoft.VSCode",
    "/Applications/iTerm.app": "com.googlecode.iterm2",
    "/Users/x/My.app.backup/Foo.app": "com.example.foo",
]

/// A chain of processes: the first is the start, each one's parent is the next, the last one's parent is launchd (1).
private func chain(_ paths: [String?], firstPID: Int32 = 900) -> FakeTable {
    var parents: [Int32: Int32] = [:]
    var executables: [Int32: String] = [:]
    for (index, path) in paths.enumerated() {
        let pid = firstPID - Int32(index)
        parents[pid] = index == paths.count - 1 ? 1 : pid - 1
        if let path { executables[pid] = path }
    }
    return FakeTable(parents: parents, paths: executables)
}

// MARK: The walk

@Test func findsTheFirstAppInTheParentChain() {
    // node (Claude) <- zsh <- login <- Terminal <- an app further up, which must not be reached.
    let fake = chain([
        "/Users/x/.local/share/claude/versions/2.1.287",
        "/bin/zsh",
        "/usr/bin/login",
        terminalApp + "/Contents/MacOS/Terminal",
        "/Applications/iTerm.app/Contents/MacOS/iTerm2",
    ])
    let fakeApps = FakeApps(apps)
    let found = ProcessAncestry.terminalBundleID(startingAt: 900, table: fake.table, bundleID: fakeApps.bundleID)
    #expect(found == "com.apple.Terminal")
    #expect(fakeApps.questions == [terminalApp], "only the nearest app was looked at")
    #expect(!fake.pathQuestions.contains(896), "the walk stopped at the first app")
}

@Test func theStartingProcessItselfCounts() {
    // The helper's parent is the process it starts from; if that is the app (Claude Desktop, a GUI wrapper), it is the answer.
    let fake = chain([terminalApp + "/Contents/MacOS/Terminal", "/bin/zsh"])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 900, table: fake.table, bundleID: FakeApps(apps).bundleID) == "com.apple.Terminal")
}

@Test func returnsNilWhenNoParentIsInsideAnApp() {
    // tmux and ssh: a server process, a login shell, sshd, launchd. No app anywhere.
    let fake = chain(["/opt/homebrew/bin/node", "/bin/zsh", "/opt/homebrew/bin/tmux", "/usr/sbin/sshd", "/usr/sbin/sshd"])
    let fakeApps = FakeApps(apps)
    #expect(ProcessAncestry.terminalBundleID(startingAt: 900, table: fake.table, bundleID: fakeApps.bundleID) == nil)
    #expect(fakeApps.questions.isEmpty, "no app path, so no bundle was ever looked up")
}

@Test(.timeLimit(.minutes(1))) func stopsOnACycleOrAMissingParent() {
    // A cycle with no app in it: 10 -> 20 -> 30 -> 10. It ends, and each process is asked about once.
    let cycle = FakeTable(parents: [10: 20, 20: 30, 30: 10], paths: [10: "/bin/a", 20: "/bin/b", 30: "/bin/c"])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 10, table: cycle.table, bundleID: FakeApps(apps).bundleID) == nil)
    #expect(cycle.pathQuestions.sorted() == [10, 20, 30], "each process of the cycle was looked at once, not round and round")

    // The same cycle with an app on it is still found.
    let appCycle = FakeTable(parents: [10: 20, 20: 10], paths: [10: "/bin/a", 20: terminalApp + "/Contents/MacOS/Terminal"])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 10, table: appCycle.table, bundleID: FakeApps(apps).bundleID) == "com.apple.Terminal")

    // A process whose parent the table cannot tell: the walk ends there, though an app sits beyond it (30 is never reached).
    let missing = FakeTable(parents: [10: 20, 30: 40], paths: [10: "/bin/a", 20: "/bin/b", 30: terminalApp + "/Contents/MacOS/Terminal"])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 10, table: missing.table, bundleID: FakeApps(apps).bundleID) == nil)
    #expect(missing.pathQuestions.sorted() == [10, 20], "20 was looked at, and then there was no parent to go on to")

    // A process that vanished (no parent, no path) is skipped over quietly.
    let gone = FakeTable(parents: [:], paths: [:])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 10, table: gone.table, bundleID: FakeApps(apps).bundleID) == nil)
}

@Test func theWalkNeverGoesToLaunchdOrBelow() {
    // pid 1 is launchd, 0 is the kernel: whatever the table says about them, they are not asked and not taken.
    let table = FakeTable(parents: [10: 1, 1: 0, 0: 0], paths: [10: "/bin/a", 1: terminalApp + "/Contents/MacOS/Terminal", 0: terminalApp + "/Contents/MacOS/Terminal"])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 10, table: table.table, bundleID: FakeApps(apps).bundleID) == nil)
    #expect(!table.pathQuestions.contains(1) && !table.pathQuestions.contains(0))
    for start: Int32 in [1, 0, -5] {
        #expect(ProcessAncestry.terminalBundleID(startingAt: start, table: table.table, bundleID: FakeApps(apps).bundleID) == nil, "start \(start)")
    }
}

@Test func theWalkGivesUpAfter32Processes() {
    func found(appAt index: Int) -> String? {
        var paths = [String?](repeating: "/bin/plain", count: 40)
        paths[index] = terminalApp + "/Contents/MacOS/Terminal"
        return ProcessAncestry.terminalBundleID(startingAt: 900, table: chain(paths).table, bundleID: FakeApps(apps).bundleID)
    }
    #expect(found(appAt: 31) == "com.apple.Terminal", "the 32nd process of the chain is still looked at")
    #expect(found(appAt: 32) == nil, "the 33rd is not")
    #expect(found(appAt: 39) == nil)
}

// MARK: Which part of the path is the app

@Test func theOutermostAppIsTheOneUsedForANestedHelperProcess() {
    // VS Code runs its terminal through helper apps nested inside its own bundle; the editor is the answer, not the helper.
    let helper = vsCodeApp + "/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper"
    let fake = chain(["/bin/zsh", helper])
    let fakeApps = FakeApps(apps)
    #expect(ProcessAncestry.terminalBundleID(startingAt: 900, table: fake.table, bundleID: fakeApps.bundleID) == "com.microsoft.VSCode")
    #expect(fakeApps.questions == [vsCodeApp], "the nested helper's own bundle was never asked about")

    // Two levels of nesting.
    let deeper = vsCodeApp + "/Contents/Frameworks/Code Helper.app/Contents/Frameworks/Inner.app/Contents/MacOS/Inner"
    let deepApps = FakeApps(apps)
    #expect(ProcessAncestry.terminalBundleID(startingAt: 900, table: chain([deeper]).table, bundleID: deepApps.bundleID) == "com.microsoft.VSCode")
    #expect(deepApps.questions == [vsCodeApp])
}

@Test func aFolderNameThatMerelyContainsDotAppIsNotAnApp() {
    let fakeApps = FakeApps(apps)
    let fake = chain(["/Users/x/My.app.backup/bin/tool", "/Users/x/Foo.apps/bin/tool", "/Users/x/app/bin/tool", "/opt/.app/bin/tool"])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 900, table: fake.table, bundleID: fakeApps.bundleID) == nil)
    #expect(fakeApps.questions.isEmpty, "none of these paths names an app, so none was looked up")

    // An app inside such a folder is the app, and its path is taken whole, up to its own name.
    let inside = FakeApps(apps)
    let nested = chain(["/Users/x/My.app.backup/Foo.app/Contents/MacOS/foo"])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 900, table: nested.table, bundleID: inside.bundleID) == "com.example.foo")
    #expect(inside.questions == ["/Users/x/My.app.backup/Foo.app"])
}

@Test func anExecutableThatIsTheAppFolderItselfIsNotInsideAnApp() {
    // Nothing runs from a path that ends at the .app folder; only a program inside it counts.
    let fakeApps = FakeApps(apps)
    let fake = chain(["/Applications/iTerm.app", "/Applications/iTerm.app/"])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 900, table: fake.table, bundleID: fakeApps.bundleID) == nil)
    #expect(fakeApps.questions.isEmpty)
}

@Test func anAppWithoutABundleIdIsSkippedAndTheNextOneIsTried() {
    let fakeApps = FakeApps(apps)
    let fake = chain([
        "/Users/x/Unbundled.app/Contents/MacOS/thing",
        "/bin/zsh",
        "/Applications/iTerm.app/Contents/MacOS/iTerm2",
    ])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 900, table: fake.table, bundleID: fakeApps.bundleID) == "com.googlecode.iterm2")
    #expect(fakeApps.questions == ["/Users/x/Unbundled.app", "/Applications/iTerm.app"])

    // Every app without one: nil.
    let none = FakeApps([:])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 900, table: fake.table, bundleID: none.bundleID) == nil)
}

// MARK: The real system

@Test func theSystemTableDescribesTheTestProcessItself() throws {
    let table = ProcessTable.system
    #expect(table.parent(getpid()) == getppid())
    let path = try #require(table.executablePath(getpid()))
    #expect(path.hasPrefix("/"), "got \(path)")
    #expect(FileManager.default.isExecutableFile(atPath: path))
    _ = table.executablePath(1)                     // launchd may or may not be readable; asking must not crash

    // A process that is not there has neither a parent nor a path.
    #expect(table.parent(Int32.max) == nil)
    #expect(table.executablePath(Int32.max) == nil)
    #expect(table.parent(-1) == nil)
}

@Test(.timeLimit(.minutes(1))) func walkingTheRealChainFromTheTestProcessDoesNotCrash() {
    // The answer depends on where the tests were started (Xcode, a terminal, ssh): an app's bundle id, or nil. Never a crash.
    let found = ProcessAncestry.terminalBundleID(startingAt: getpid())
    if let found { #expect(!found.isEmpty) }
    #expect(ProcessAncestry.terminalBundleID(startingAt: Int32.max) == nil)
}

@Test func theBundleIdOfAnAppIsReadFromItsInfoPlist() throws {
    let directory = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }

    let app = directory.appendingPathComponent("Thing.app")
    try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    let info: [String: Any] = ["CFBundleIdentifier": "com.example.thing", "CFBundleName": "Thing"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: app.appendingPathComponent("Contents/Info.plist"))
    #expect(ProcessAncestry.bundleIDOfApp(app.path) == "com.example.thing")

    // A folder with no Info.plist, and a path that is not there: no bundle id.
    let bare = directory.appendingPathComponent("Bare.app")
    try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
    #expect(ProcessAncestry.bundleIDOfApp(bare.path) == nil)
    #expect(ProcessAncestry.bundleIDOfApp(directory.appendingPathComponent("Missing.app").path) == nil)

    // The default really is what the walk uses: a fake table whose app is the one just made.
    let fake = chain(["/bin/zsh", app.path + "/Contents/MacOS/thing"])
    #expect(ProcessAncestry.terminalBundleID(startingAt: 900, table: fake.table) == "com.example.thing")
}
