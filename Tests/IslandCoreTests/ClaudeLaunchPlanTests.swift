import Foundation
import Testing
@testable import IslandCore

// These tests really run `plan.shellCommand` in /bin/sh and /bin/zsh against a stub `claude` that records what it received.
// That is the proof the spoken text (untrusted) reaches claude byte for byte and is never interpreted by a shell.
// Everything lives in a throwaway directory from makeTempDirectory(); no real claude, no home directory, nothing outside it.
// Text is compared as bytes (Data): Swift String == treats NFC and NFD as equal and would hide a changed encoding.

private struct Sandbox {
    let root: URL
    let promptDirectory: URL
    let binDirectory: URL
    let output: URL
    var outputPWD: URL { URL(fileURLWithPath: output.path + ".pwd") }

    init() throws {
        root = makeTempDirectory()
        promptDirectory = root.appendingPathComponent("prompts", isDirectory: true)
        binDirectory = root.appendingPathComponent("bin", isDirectory: true)
        output = root.appendingPathComponent("received.txt")
        try FileManager.default.createDirectory(at: binDirectory, withIntermediateDirectories: true)
        // The stub writes its first argument exactly (printf '%s' adds nothing) and where it was started.
        let script = """
        #!/bin/sh
        printf '%s' "$1" > "$ISLAND_STUB_OUT"
        pwd -P > "$ISLAND_STUB_OUT.pwd"
        """
        let stub = binDirectory.appendingPathComponent("claude")
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func plan(_ prompt: String, folder: URL? = nil, fileName: String = UUID().uuidString) throws -> ClaudeLaunchPlan {
        try ClaudeLaunchPlan.make(prompt: prompt, folder: folder, promptDirectory: promptDirectory, fileName: fileName)
    }

    /// Runs the one-line command in `shell` with the stub first on PATH. Returns the exit status.
    ///
    /// `prelude` runs first in the same shell (used to define hostile functions and aliases like an rc file would).
    /// With `viaEval` the line is run through `eval "$ISLAND_LINE"` so that aliases defined by the prelude are really
    /// expanded (a shell parses an alias only when it reads the later command, and a `-c` string is parsed up front).
    /// `path` replaces the PATH (default: the stub's folder first, then /usr/bin and /bin).
    @discardableResult
    func run(_ plan: ClaudeLaunchPlan, shell: String = "/bin/sh", prelude: String = "", viaEval: Bool = false,
             path: String? = nil, after: String = "") throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        let script: String
        if viaEval {
            script = (prelude.isEmpty ? "" : prelude + "\n") + "eval \"$ISLAND_LINE\""
        } else {
            script = (prelude.isEmpty ? "" : prelude + "\n") + plan.shellCommand
        }
        let full = after.isEmpty ? script : script + "\n" + after
        process.arguments = shell.hasSuffix("zsh") ? ["-f", "-c", full] : ["-c", full]
        process.environment = [
            "PATH": path ?? "\(binDirectory.path):/usr/bin:/bin",
            "ISLAND_STUB_OUT": output.path,
            "ISLAND_LINE": plan.shellCommand,
            "HOME": root.path,
        ]
        process.currentDirectoryURL = root
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The exact bytes claude received as its first argument, nil if it never ran.
    func received() -> Data? { try? Data(contentsOf: output) }

    func receivedDirectory() -> String? {
        (try? String(contentsOf: outputPWD, encoding: .utf8))?.trimmingCharacters(in: .newlines)
    }

    func forgetReceived() {
        try? FileManager.default.removeItem(at: output)
        try? FileManager.default.removeItem(at: outputPWD)
    }
}

private func bytes(_ text: String) -> Data { Data(text.utf8) }

private func permissions(of url: URL) -> Int {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

/// What `pwd -P` prints: symlinks resolved with realpath (Foundation's resolvingSymlinksInPath drops the /private prefix).
private func realPath(_ url: URL) -> String {
    guard let resolved = realpath(url.path, nil) else { return url.path }
    defer { free(resolved) }
    return String(cString: resolved)
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

// MARK: - the file

@Test func theFileIsPrivateAndHoldsTheExactText() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try sandbox.plan("open the jira board and check OPS-1")
    #expect(permissions(of: plan.promptFile) == 0o600)
    #expect(permissions(of: sandbox.promptDirectory) == 0o700)
    #expect(try Data(contentsOf: plan.promptFile) == bytes("open the jira board and check OPS-1"))
    #expect(plan.promptFile.deletingLastPathComponent().path == sandbox.promptDirectory.path)
}

@Test func onlyTrailingNewlinesAreTrimmedFromTheFile() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try sandbox.plan("first line\nsecond line\n\n")
    #expect(try Data(contentsOf: plan.promptFile) == bytes("first line\nsecond line"))
}

@Test func aTrailingCarriageReturnIsTrimmed() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    for text in ["first line\r", "first line\r\n", "first line\n\r\n\r"] {
        let plan = try sandbox.plan(text)
        #expect(try Data(contentsOf: plan.promptFile) == bytes("first line"), "\(text.debugDescription)")
    }
}

@Test func nulCharactersAreDroppedBeforeTheTextIsWritten() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try sandbox.plan("ab\u{0}cd ef\u{0}")
    #expect(try Data(contentsOf: plan.promptFile) == bytes("abcd ef"))
    #expect(try sandbox.run(plan) == 0)
    #expect(sandbox.received() == bytes("abcd ef"))
}

@Test func theFileNameIsUsedAndAnExistingFileIsNeverOverwritten() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try sandbox.plan("one two", fileName: "fixed-name")
    #expect(plan.promptFile.lastPathComponent == "fixed-name")
    #expect(throws: ClaudeLaunchPlanError.cannotWritePromptFile(errno: EEXIST)) {
        try sandbox.plan("three four", fileName: "fixed-name")
    }
    #expect(try Data(contentsOf: plan.promptFile) == bytes("one two"))
}

@Test func aFileNameThatEscapesTheDirectoryIsRejected() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    for name in ["../escape", "a/b", "", ".", ".."] {
        #expect(throws: ClaudeLaunchPlanError.invalidFileName, "\(name.debugDescription)") {
            try sandbox.plan("x y", fileName: name)
        }
    }
    #expect(!exists(sandbox.root.appendingPathComponent("escape")))
}

@Test func thePromptFilePathNeverContainsTheSpokenText() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let spoken = "supersecretphrase"
    let plan = try sandbox.plan(spoken)
    #expect(!plan.promptFile.path.contains(spoken))
    #expect(!plan.shellCommand.contains(spoken))
}

// MARK: - the prompt directory

@Test func anExistingDirectoryOfOursIsTightenedToPrivate() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    try FileManager.default.createDirectory(at: sandbox.promptDirectory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o755])
    #expect(permissions(of: sandbox.promptDirectory) == 0o755)
    let plan = try sandbox.plan("some words")
    #expect(permissions(of: sandbox.promptDirectory) == 0o700)
    #expect(exists(plan.promptFile))
}

@Test func aSymlinkAsThePromptDirectoryIsRejected() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let real = sandbox.root.appendingPathComponent("real", isDirectory: true)
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: sandbox.promptDirectory, withDestinationURL: real)
    #expect(throws: ClaudeLaunchPlanError.unsafePromptDirectory) { try sandbox.plan("some words") }
    #expect((try? FileManager.default.contentsOfDirectory(atPath: real.path)) == [])
}

@Test func aRegularFileAsThePromptDirectoryIsRejected() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    try Data().write(to: sandbox.promptDirectory)
    #expect(throws: ClaudeLaunchPlanError.unsafePromptDirectory) { try sandbox.plan("some words") }
}

@Test(.enabled(if: getuid() != 0, "needs a directory that belongs to someone else"))
func aDirectoryOwnedBySomeoneElseIsRejectedAndLeftAlone() throws {
    // /usr/bin is owned by root. Nothing is written there and its mode is not touched.
    let before = permissions(of: URL(fileURLWithPath: "/usr/bin"))
    #expect(throws: ClaudeLaunchPlanError.unsafePromptDirectory) {
        try ClaudeLaunchPlan.make(prompt: "some words", folder: nil, promptDirectory: URL(fileURLWithPath: "/usr/bin"))
    }
    #expect(permissions(of: URL(fileURLWithPath: "/usr/bin")) == before)
}

// MARK: - the command

@Test func theCommandHasTheDocumentedShape() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let folder = URL(fileURLWithPath: "/Users/someone/work", isDirectory: true)
    let plan = try sandbox.plan("hello there", folder: folder)
    let file = plan.promptFile.path
    #expect(plan.shellCommand == "command -v claude >/dev/null 2>&1 && builtin cd '/Users/someone/work' && "
        + "{ __island_p=$(command cat '\(file)'); command rm -f '\(file)'; claude \"$__island_p\"; }; unset __island_p")
}

@Test func noFolderMeansNoCd() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try sandbox.plan("hello there", folder: nil)
    let file = plan.promptFile.path
    #expect(plan.shellCommand == "command -v claude >/dev/null 2>&1 && "
        + "{ __island_p=$(command cat '\(file)'); command rm -f '\(file)'; claude \"$__island_p\"; }; unset __island_p")
    #expect(!plan.shellCommand.contains("cd "))
}

@Test func aCustomClaudeCommandIsUsed() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try ClaudeLaunchPlan.make(prompt: "hi there", folder: nil, claudeCommand: "/opt/bin/claude --model opus",
                                         promptDirectory: sandbox.promptDirectory)
    #expect(plan.shellCommand.hasPrefix("command -v /opt/bin/claude >/dev/null 2>&1 && {"), "the program is looked for, not its options")
    #expect(plan.shellCommand.hasSuffix("; /opt/bin/claude --model opus \"$__island_p\"; }; unset __island_p"))
}

@Test func aBlankClaudeCommandIsRejected() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    for command in ["", " ", "   ", "\u{00A0}"] {
        #expect(throws: ClaudeLaunchPlanError.emptyClaudeCommand, "\(command.debugDescription)") {
            try ClaudeLaunchPlan.make(prompt: "hi there", folder: nil, claudeCommand: command,
                                      promptDirectory: sandbox.promptDirectory)
        }
    }
    #expect(!exists(sandbox.promptDirectory))
}

@Test func theCommandIsOneLineEvenWhenThePromptIsNot() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try sandbox.plan("line1\nline2\r\nline3", folder: sandbox.root)
    #expect(!plan.shellCommand.contains("\n"))
    #expect(!plan.shellCommand.contains("\r"))
    #expect(!plan.shellCommand.unicodeScalars.contains(where: { $0.value < 0x20 }))
}

@Test func aSingleQuoteInAPathIsEscaped() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let folder = URL(fileURLWithPath: "/tmp/it's here", isDirectory: true)
    let plan = try sandbox.plan("hi there", folder: folder)
    #expect(plan.shellCommand.contains("builtin cd '/tmp/it'\\''s here'"))
}

@Test func controlCharactersInPathsAndTheCommandAreRejected() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    // CRLF is one Character in Swift, so the check has to look at unicode scalars. Tab, DEL and ESC are rejected too. (A NUL in a URL path is percent-encoded by Foundation before this code sees it, so NUL is tested for the command string only.)
    let bad = ["two\nlines", "two\r\nlines", "two\rlines", "tab\there", "del\u{7F}here", "esc\u{1B}here"]
    for name in bad {
        let folder = URL(fileURLWithPath: "/tmp/\(name)", isDirectory: true)
        #expect(throws: ClaudeLaunchPlanError.unsafeCharacter, "folder \(name.debugDescription)") {
            try sandbox.plan("hi there", folder: folder)
        }
        #expect(throws: ClaudeLaunchPlanError.unsafeCharacter, "command \(name.debugDescription)") {
            try ClaudeLaunchPlan.make(prompt: "hi there", folder: nil, claudeCommand: "claude \(name)",
                                      promptDirectory: sandbox.promptDirectory)
        }
        let directory = sandbox.root.appendingPathComponent(name, isDirectory: true)
        #expect(throws: ClaudeLaunchPlanError.unsafeCharacter, "directory \(name.debugDescription)") {
            try ClaudeLaunchPlan.make(prompt: "hi there", folder: nil, promptDirectory: directory)
        }
    }
    #expect(!exists(sandbox.promptDirectory))
    #expect(throws: ClaudeLaunchPlanError.unsafeCharacter) {
        try ClaudeLaunchPlan.make(prompt: "hi there", folder: nil, claudeCommand: "claude\u{0}--x",
                                  promptDirectory: sandbox.promptDirectory)
    }
}

// MARK: - what is written: leading dash and single words

@Test func aLeadingDashGetsAGuardSpaceEvenWhenTheDashIsFollowedByACombiningMark() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    // "-" + U+0301 is one Character that is not hasPrefix("-"), but the first byte is still a dash.
    let text = "-\u{0301}x with words"
    #expect(!text.hasPrefix("-"))
    let plan = try sandbox.plan(text)
    #expect(try Data(contentsOf: plan.promptFile) == bytes(" " + text))
}

@Test func aSingleWordGetsAGuardSpaceSoItCannotBeASubcommand() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    for word in ["update", "doctor", "mcp", "config", "hello"] {
        sandbox.forgetReceived()
        let plan = try sandbox.plan(word)
        #expect(try sandbox.run(plan) == 0)
        #expect(sandbox.received() == bytes(" " + word), "\(word)")
    }
}

@Test func aMultiWordPromptGetsNoExtraSpace() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try sandbox.plan("a - b")
    #expect(try sandbox.run(plan) == 0)
    #expect(sandbox.received() == bytes("a - b"))
}

@Test func anEmptyPromptStaysEmpty() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try sandbox.plan("\n")
    #expect(try Data(contentsOf: plan.promptFile) == Data())
}

// MARK: - running it

private func hostilePrompts(marker: URL) -> [String] {
    [
        "it's \"quoted\"",
        "`touch \(marker.path)`",
        "$(touch \(marker.path))",
        "a; rm -rf /nonexistent",
        "line1\nline2",
        "ünïcödé 你好",
        "$HOME ${PATH} \\n \\\\ %s %d ~ * ? ! #",
        "'; touch \(marker.path); echo '",
        "\"; touch \(marker.path); echo \"",
        "a && touch \(marker.path)",
        "a | touch \(marker.path)",
        "a > \(marker.path).redirect",
        "  leading and trailing spaces  ",
        "tab\tseparated",
        // The same letters decomposed (NFD) and precomposed (NFC) are equal as Swift Strings but not as bytes.
        "cafe\u{0301} cre\u{0300}me",
        "caf\u{00E9} cr\u{00E8}me",
    ]
}

@Test(arguments: ["/bin/sh", "/bin/zsh"])
func hostileTextArrivesUnchanged(shell: String) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let marker = sandbox.root.appendingPathComponent("must-never-exist-\(UUID().uuidString)")
    for text in hostilePrompts(marker: marker) {
        sandbox.forgetReceived()
        let plan = try sandbox.plan(text)
        let status = try sandbox.run(plan, shell: shell)
        #expect(status == 0, "\(shell) \(text.debugDescription)")
        #expect(sandbox.received() == bytes(text), "\(shell) \(text.debugDescription)")
        #expect(!exists(marker), "\(shell) ran part of \(text.debugDescription)")
        #expect(!exists(URL(fileURLWithPath: marker.path + ".redirect")), "\(shell) \(text.debugDescription)")
    }
}

@Test func unicodeInNFDArrivesByteIdentical() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let nfd = "re\u{0301}sume\u{0301} cafe\u{0301}"
    let nfc = "r\u{00E9}sum\u{00E9} caf\u{00E9}"
    #expect(nfd == nfc)                              // equal as Swift Strings...
    #expect(Data(nfd.utf8) != Data(nfc.utf8))        // ...but not as bytes, which is why the tests compare bytes
    let plan = try sandbox.plan(nfd)
    #expect(try sandbox.run(plan) == 0)
    #expect(sandbox.received() == Data(nfd.utf8))
    #expect(sandbox.received() != Data(nfc.utf8))
}

@Test(arguments: ["/bin/sh", "/bin/zsh"])
func aVeryLargePromptRoundTrips(shell: String) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let unit = "word 'q' \"d\" $x `y` ü 你 "
    var text = ""
    while text.count < 200_000 { text += unit }
    text = String(text.prefix(200_000))
    let plan = try sandbox.plan(text)
    #expect(plan.shellCommand.count < 1_000)
    #expect(try sandbox.run(plan, shell: shell) == 0)
    #expect(sandbox.received() == bytes(text))
}

@Test func aLeadingDashIsNotAnOption() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    for text in ["-p do something", "--dangerously-skip-permissions", "-"] {
        sandbox.forgetReceived()
        let plan = try sandbox.plan(text)
        #expect(try sandbox.run(plan) == 0)
        let received = sandbox.received() ?? Data()
        #expect(received.first != UInt8(ascii: "-"), "\(text.debugDescription)")
        #expect(received == bytes(" " + text))
    }
}

@Test func thePromptFileIsRemovedAfterTheCommandRuns() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try sandbox.plan("hello there")
    #expect(exists(plan.promptFile))
    #expect(try sandbox.run(plan) == 0)
    #expect(!exists(plan.promptFile))
    #expect(sandbox.received() == bytes("hello there"))
}

@Test(arguments: ["/bin/sh", "/bin/zsh"])
func aMissingFolderLeavesTheFileAndRunsNothing(shell: String) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let missing = sandbox.root.appendingPathComponent("no-such-folder-\(UUID().uuidString)", isDirectory: true)
    let plan = try sandbox.plan("hello there", folder: missing)
    try sandbox.run(plan, shell: shell)
    // claude never ran: a failed cd must not fall through to running it in the wrong folder.
    #expect(sandbox.received() == nil, "\(shell)")
    // The file is not taken, so Island does not count the prompt as sent; its controller removes the file after its wait.
    #expect(exists(plan.promptFile), "\(shell)")
}

/// A folder of recording stand-ins for `cat` and `rm` and no `claude`: put first on PATH, they show whether the line ran any of
/// them (`command cat` and `command rm` skip functions and aliases, not PATH).
private func recordingBin(in sandbox: Sandbox) throws -> (bin: URL, log: URL) {
    let bin = sandbox.root.appendingPathComponent("bin-without-claude", isDirectory: true)
    let log = sandbox.root.appendingPathComponent("ran.txt")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    for name in ["cat", "rm"] {
        let tool = bin.appendingPathComponent(name)
        try "#!/bin/sh\necho \(name) >> '\(log.path)'\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    }
    return (bin, log)
}

@Test(arguments: ["/bin/sh", "/bin/zsh"])
func claudeNotOnThePathLeavesTheFileAndRunsNothingElse(shell: String) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let (bin, log) = try recordingBin(in: sandbox)
    let folder = sandbox.root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let plan = try sandbox.plan("some words here", folder: folder)
    let report = sandbox.root.appendingPathComponent("after.txt")
    // No folder on this PATH has `claude` (the stub's folder is left out).
    let status = try sandbox.run(plan, shell: shell, path: "\(bin.path):/usr/bin:/bin",
                                 after: "printf '%s|%s' \"$(pwd -P)\" \"${__island_p-unset}\" > '\(report.path)'")
    #expect(status == 0, "\(shell): the line ends cleanly")
    #expect(try Data(contentsOf: plan.promptFile) == bytes("some words here"), "\(shell): the file stays, untouched")
    #expect(!exists(log), "\(shell): neither cat nor rm ran")
    #expect(sandbox.received() == nil)
    #expect(try Data(contentsOf: report) == bytes(realPath(sandbox.root) + "|unset"), "\(shell): no cd, no variable left")
}

@Test(arguments: ["/bin/sh", "/bin/zsh"])
func aClaudeFunctionOrAliasCountsAsFound(shell: String) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let stub = sandbox.binDirectory.appendingPathComponent("claude").path
    let noStub = "/usr/bin:/bin"
    // A function of the person's own named claude.
    let function = "claude() { '\(stub)' \"$@\"; }"
    let plan = try sandbox.plan("words for a function", folder: nil)
    #expect(try sandbox.run(plan, shell: shell, prelude: function, path: noStub) == 0, "\(shell)")
    #expect(sandbox.received() == bytes("words for a function"), "\(shell)")
    #expect(!exists(plan.promptFile), "\(shell)")
    // An alias (parsed after it exists, as the person's shell would).
    sandbox.forgetReceived()
    let aliased = try sandbox.plan("words for an alias", folder: nil)
    #expect(try sandbox.run(aliased, shell: shell, prelude: "alias claude='\(stub)'", viaEval: true, path: noStub) == 0, "\(shell)")
    #expect(sandbox.received() == bytes("words for an alias"), "\(shell)")
    #expect(!exists(aliased.promptFile), "\(shell)")
}

@Test func aFolderWithQuotesDollarsAndSpacesWorks() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let folder = sandbox.root.appendingPathComponent("it's $HOME `x` & a folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for shell in ["/bin/sh", "/bin/zsh"] {
        sandbox.forgetReceived()
        let plan = try sandbox.plan("go now", folder: folder)
        #expect(try sandbox.run(plan, shell: shell) == 0, "\(shell)")
        #expect(sandbox.received() == bytes("go now"), "\(shell)")
        #expect(sandbox.receivedDirectory() == realPath(folder), "\(shell)")
        #expect(!exists(plan.promptFile))
    }
}

@Test func aPromptDirectoryWithAQuoteWorks() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let directory = sandbox.root.appendingPathComponent("it's prompts $x", isDirectory: true)
    let plan = try ClaudeLaunchPlan.make(prompt: "hello there", folder: nil, promptDirectory: directory)
    #expect(try sandbox.run(plan) == 0)
    #expect(sandbox.received() == bytes("hello there"))
    #expect(!exists(plan.promptFile))
}

@Test func theCommandRunsFromTheFolderGiven() throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let folder = sandbox.root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let plan = try sandbox.plan("do it", folder: folder)
    #expect(try sandbox.run(plan) == 0)
    #expect(sandbox.receivedDirectory() == realPath(folder))
}

@Test(arguments: ["/bin/sh", "/bin/zsh"])
func theSpokenTextDoesNotLingerInTheShellAfterwards(shell: String) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let plan = try sandbox.plan("some secret words")
    let report = sandbox.root.appendingPathComponent("vars.txt")
    // After the line the helper variable is gone and a user's own `p` is untouched (never exported or clobbered).
    let script = "p=mine; \(plan.shellCommand)\nprintf '%s|%s' \"$p\" \"${__island_p-unset}\" > '\(report.path)'"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: shell)
    process.arguments = shell.hasSuffix("zsh") ? ["-f", "-c", script] : ["-c", script]
    process.environment = ["PATH": "\(sandbox.binDirectory.path):/usr/bin:/bin", "ISLAND_STUB_OUT": sandbox.output.path]
    try process.run()
    process.waitUntilExit()
    #expect(sandbox.received() == bytes("some secret words"))
    #expect(try Data(contentsOf: report) == bytes("mine|unset"))
}

// MARK: - the person's own shell setup (aliases and functions from rc files)

/// Functions that replace cat, rm and cd the way a shell setup can (zoxide's cd, a colouring cat, rm as trash).
private let hostileFunctions = """
cat() { echo HIJACKED; }
rm() { echo "rm called" >&2; }
cd() { builtin cd /; }
"""

@Test(arguments: ["/bin/sh", "/bin/zsh"])
func functionsReplacingCatRmAndCdDoNotChangeTheResult(shell: String) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let folder = sandbox.root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let text = "it's \"quoted\" $(x) words"
    let plan = try sandbox.plan(text, folder: folder)
    #expect(try sandbox.run(plan, shell: shell, prelude: hostileFunctions) == 0, "\(shell)")
    #expect(sandbox.received() == bytes(text), "\(shell)")
    #expect(!exists(plan.promptFile), "\(shell) rm was replaced and the file stayed")
    #expect(sandbox.receivedDirectory() == realPath(folder), "\(shell) cd was replaced and claude started elsewhere")
}

@Test(arguments: ["/bin/sh", "/bin/zsh"])
func aMissingFolderStillStopsTheLineWhenCdIsReplaced(shell: String) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let missing = sandbox.root.appendingPathComponent("no-such-folder-\(UUID().uuidString)", isDirectory: true)
    let plan = try sandbox.plan("some words here", folder: missing)
    // A cd that falls back to "/" (like zoxide's fuzzy match) would let the line carry on in the wrong folder.
    try sandbox.run(plan, shell: shell, prelude: hostileFunctions)
    #expect(sandbox.received() == nil, "\(shell) claude ran although the folder is missing")
    #expect(exists(plan.promptFile), "\(shell): not taken, so not counted as sent")
}

@Test(arguments: ["/bin/sh", "/bin/zsh"])
func aliasesReplacingCatRmAndCdDoNotChangeTheResult(shell: String) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let folder = sandbox.root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let text = "plain words here"
    let plan = try sandbox.plan(text, folder: folder)
    // viaEval makes the shell parse the line after the aliases exist, so they really apply to the first word of each command.
    let aliases = "alias cat='echo HIJACKED'; alias rm='echo rm-called'; alias cd='builtin cd /'"
    #expect(try sandbox.run(plan, shell: shell, prelude: aliases, viaEval: true) == 0, "\(shell)")
    #expect(sandbox.received() == bytes(text), "\(shell)")
    #expect(!exists(plan.promptFile), "\(shell)")
    #expect(sandbox.receivedDirectory() == realPath(folder), "\(shell)")
}

@Test(arguments: ["/bin/sh", "/bin/zsh"])
func aMissingFolderStillStopsTheLineWhenCdIsAnAlias(shell: String) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    let missing = sandbox.root.appendingPathComponent("no-such-folder-\(UUID().uuidString)", isDirectory: true)
    let plan = try sandbox.plan("some words here", folder: missing)
    try sandbox.run(plan, shell: shell, prelude: "alias cd='builtin cd /'", viaEval: true)
    #expect(sandbox.received() == nil, "\(shell)")
    #expect(exists(plan.promptFile), "\(shell)")
}
