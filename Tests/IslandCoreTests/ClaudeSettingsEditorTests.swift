import Darwin
import Foundation
import Testing
@testable import IslandCore

// Connect and Disconnect for Claude Code's settings file, as pure Data-in, Data-out editing, plus where the file is and how it is
// backed up. Everything here is synthetic JSON and temp folders: nothing reads, writes or backs up the person's real settings.

// MARK: Fixtures and helpers

private let helper = "/Applications/Island.app/Contents/Helpers/island-hook"
private let socket = "/tmp/island-agents/agents.sock"
private let marker = "--managed-by-island"
private let sixEvents = ["PermissionRequest", "PostToolUse", "PostToolUseFailure", "Stop", "UserPromptSubmit", "SessionEnd"]

/// A settings file with plenty the editor must not disturb: every kind of JSON value, a slash, non-ASCII text, and the
/// person's own hooks (one on an event Island also uses, two on events it does not).
private let personsSettings = Data("""
{
  "theme": "dark",
  "model": "opus",
  "env": { "A": "1", "HINT": "/usr/bin" },
  "permissions": { "allow": ["Bash(ls:*)"], "deny": [] },
  "cleanupPeriodDays": 30,
  "verbose": true,
  "statusLine": null,
  "ratio": 0.25,
  "emoji": "caf\\u00e9 \\u2603",
  "url": "https://example.com/a/b",
  "hooks": {
    "Stop": [ { "hooks": [ { "type": "command", "command": "/usr/local/bin/notify-me", "timeout": 5 } ] } ],
    "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "/usr/local/bin/check-bash" } ] } ],
    "Notification": [ { "hooks": [ { "type": "command", "command": "say hi" } ] } ]
  }
}
""".utf8)

private func json(_ text: String) -> Data { Data(text.utf8) }

private func object(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func groups(_ root: [String: Any], _ event: String) -> [[String: Any]] {
    ((root["hooks"] as? [String: Any])?[event] as? [[String: Any]]) ?? []
}

private func entries(_ root: [String: Any], _ event: String) -> [[String: Any]] {
    groups(root, event).flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
}

/// The hook objects whose command carries the marker as a word of its own, on every event.
private func markedEntries(_ root: [String: Any]) -> [(event: String, entry: [String: Any])] {
    let hooks = root["hooks"] as? [String: Any] ?? [:]
    return hooks.keys.sorted().flatMap { event in
        entries(root, event).filter { (($0["command"] as? String) ?? "").split(separator: " ").contains(Substring(marker)) }
            .map { (event, $0) }
    }
}

private func markedEntries(_ root: [String: Any], _ event: String) -> [[String: Any]] {
    markedEntries(root).filter { $0.event == event }.map(\.entry)
}

/// JSON value equality, the way a reader of the file would see it.
private func same(_ left: Any?, _ right: Any?) -> Bool {
    switch (left, right) {
    case (nil, nil): true
    case let (left?, right?): (left as AnyObject).isEqual(right)
    default: false
    }
}

/// The settings with the hooks key taken out: "everything else".
private func withoutHooks(_ root: [String: Any]) -> NSDictionary {
    var copy = root
    copy.removeValue(forKey: "hooks")
    return copy as NSDictionary
}

private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("ClaudeSettingsEditorTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func permissions(of url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

/// What a real shell makes of the command line: its words, one per NUL, with nothing expanded.
private func wordsAsAShellReadsThem(_ command: String, shell: String) throws -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: shell)
    process.arguments = ["-c", "printf '%s\\0' " + command]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return output.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) }
}

// MARK: Connect

@Test func connectAddsMarkedEntriesForTheSixEventsAndKeepsEverythingElse() throws {
    let before = try object(personsSettings)
    let output = try ClaudeSettingsEditor.connect(into: personsSettings, helperPath: helper, socketPath: socket)
    let after = try object(output)

    // Exactly the six events carry a marked entry, one each; there is no Notification and no PreToolUse hook of Island's.
    #expect(Set(markedEntries(after).map(\.event)) == Set(sixEvents))
    for event in sixEvents { #expect(markedEntries(after, event).count == 1, "one marked entry on \(event)") }
    #expect(markedEntries(after, "Notification").isEmpty)
    #expect(markedEntries(after, "PreToolUse").isEmpty)

    // The permission hook waits (timeout 600, not async); the five reporting hooks are async and carry no timeout.
    let permission = try #require(markedEntries(after, "PermissionRequest").first)
    #expect(permission["type"] as? String == "command")
    #expect(permission["timeout"] as? Int == 600)
    #expect(permission["async"] == nil)
    for event in sixEvents.dropFirst() {
        let entry = try #require(markedEntries(after, event).first)
        #expect(entry["type"] as? String == "command")
        #expect(entry["async"] as? Bool == true, "\(event) is async")
        #expect(entry["timeout"] == nil)
    }
    // Real Claude Code accepted these groups with no matcher (the spike); a matcher is never written.
    for event in sixEvents {
        let ours = groups(after, event).filter { !markedEntries(["hooks": [event: [$0]]], event).isEmpty }
        #expect(ours.count == 1 && ours[0]["matcher"] == nil, "\(event): our group has no matcher")
    }

    // Everything the person had survives as JSON values: the other keys, their own hooks (ours come after theirs).
    #expect(withoutHooks(after) == withoutHooks(before))
    let beforeHooks = try #require(before["hooks"] as? [String: Any])
    #expect(same(groups(after, "Stop").first, (beforeHooks["Stop"] as? [Any])?.first), "own Stop hook first and unchanged")
    #expect(groups(after, "Stop").count == 2)
    let afterHooks = try #require(after["hooks"] as? [String: Any])
    #expect(same(afterHooks["PreToolUse"], beforeHooks["PreToolUse"]), "own PreToolUse hook untouched")
    #expect(same(afterHooks["Notification"], beforeHooks["Notification"]), "own Notification hook untouched")

    // The file is written the way the brief says: pretty, sorted, slashes as they are, one newline at the end.
    let written = text(output)
    #expect(written.hasSuffix("}\n") && !written.hasSuffix("\n\n"))
    #expect(written.contains("https://example.com/a/b") && !written.contains("\\/"))
    #expect(written.contains("\n  \"theme\""))
    let keyOrder = ["cleanupPeriodDays", "emoji", "env", "hooks", "model", "permissions", "ratio", "statusLine", "theme", "url", "verbose"]
    let positions = keyOrder.compactMap { written.range(of: "\n  \"\($0)\"")?.lowerBound }
    #expect(positions.count == keyOrder.count && positions == positions.sorted(), "top-level keys are sorted")
}

@Test func connectTwiceAddsNothingNew() throws {
    let once = try ClaudeSettingsEditor.connect(into: personsSettings, helperPath: helper, socketPath: socket)
    let twice = try ClaudeSettingsEditor.connect(into: once, helperPath: helper, socketPath: socket)
    #expect(once == twice, "connecting again gives the very same file")
    let after = try object(twice)
    #expect(markedEntries(after).count == 6)
    #expect(groups(after, "Stop").count == 2, "the person's group and ours, not a third")

    let fresh = try ClaudeSettingsEditor.connect(into: nil, helperPath: helper, socketPath: socket)
    #expect(try ClaudeSettingsEditor.connect(into: fresh, helperPath: helper, socketPath: socket) == fresh)
}

@Test func connectRepairsAStaleMarkedEntryForAnotherPathAndLeavesNoDuplicate() throws {
    let moved = "/Users/jo/Applications/Island.app/Contents/Helpers/island-hook"
    let oldSocket = "/tmp/old-island/agents.sock"
    // An older Island put these on: other helper, other socket, and a Notification hook that Island no longer installs.
    var stale = try object(ClaudeSettingsEditor.connect(into: personsSettings, helperPath: moved, socketPath: oldSocket))
    var hooks = try #require(stale["hooks"] as? [String: Any])
    hooks["Notification"] = (hooks["Notification"] as? [Any] ?? []) + [[
        "hooks": [["type": "command", "command": "\(moved) --socket \(oldSocket) --event Notification --managed-by-island"]],
    ]]
    stale["hooks"] = hooks
    let staleData = try JSONSerialization.data(withJSONObject: stale)

    let repaired = try object(ClaudeSettingsEditor.connect(into: staleData, helperPath: helper, socketPath: socket))
    #expect(Set(markedEntries(repaired).map(\.event)) == Set(sixEvents), "the old Notification entry is gone")
    for item in markedEntries(repaired) {
        let command = try #require(item.entry["command"] as? String)
        #expect(command.hasPrefix(helper + " ") && command.contains(socket), "\(item.event) now points at the new helper and socket")
        #expect(!command.contains(moved) && !command.contains(oldSocket))
    }
    #expect(markedEntries(repaired).count == 6, "no duplicates")
    // The person's own hooks, including the one on Notification, are still all there.
    #expect(entries(repaired, "Notification").count == 1)
    #expect(entries(repaired, "Notification").first?["command"] as? String == "say hi")
    #expect(entries(repaired, "Stop").first?["command"] as? String == "/usr/local/bin/notify-me")
    #expect(try ClaudeSettingsEditor.isConnected(ClaudeSettingsEditor.connect(into: staleData, helperPath: helper, socketPath: socket), helperPath: helper))
}

@Test func noFileMeansANewMinimalFile() throws {
    let output = try ClaudeSettingsEditor.connect(into: nil, helperPath: helper, socketPath: socket)
    let root = try object(output)
    #expect(Set(root.keys) == ["hooks"])
    #expect(Set((root["hooks"] as? [String: Any] ?? [:]).keys) == Set(sixEvents))
    #expect(markedEntries(root).count == 6)
    for event in sixEvents { #expect(groups(root, event).count == 1) }
    #expect(text(output).hasSuffix("\n"))
    #expect(ClaudeSettingsEditor.isConnected(output, helperPath: helper))
}

@Test func emptyOrWhitespaceDataStartsFresh() throws {
    let fresh = try ClaudeSettingsEditor.connect(into: nil, helperPath: helper, socketPath: socket)
    for blank in [Data(), json("   "), json("\n"), json(" \t\r\n ")] {
        #expect(try ClaudeSettingsEditor.connect(into: blank, helperPath: helper, socketPath: socket) == fresh)
        #expect(try ClaudeSettingsEditor.disconnect(from: blank) == blank, "nothing to remove from a blank file")
        #expect(!ClaudeSettingsEditor.isConnected(blank, helperPath: helper))
        #expect(!ClaudeSettingsEditor.hasManagedEntries(blank))
    }
}

@Test func aFileThatDoesNotParseIsNeverRewrittenAndThrows() throws {
    let notObjects = [
        "{\"hooks\": ", "not json", "[1, 2]", "\"text\"", "null", "42", "true", "[]",
        "{ \"a\": 1, }", "{ \"a\": [1,\n] }", "{ \"hooks\": { \"Stop\": [], } }",   // a trailing comma is not JSON
        "{ // a comment\n \"a\": 1 }", "{ /* a comment */ \"a\": 1 }", "{ 'a': 1 }",   // nor are comments or single quotes
    ]
    for text in notObjects {
        let data = json(text)
        #expect(throws: ClaudeSettingsError.notJSONObject, "connect: \(text)") {
            try ClaudeSettingsEditor.connect(into: data, helperPath: helper, socketPath: socket)
        }
        #expect(throws: ClaudeSettingsError.notJSONObject, "disconnect: \(text)") {
            try ClaudeSettingsEditor.disconnect(from: data)
        }
        #expect(!ClaudeSettingsEditor.isConnected(data, helperPath: helper), "isConnected never throws: \(text)")
        #expect(!ClaudeSettingsEditor.hasManagedEntries(data), "hasManagedEntries never throws: \(text)")
    }
    #expect(throws: ClaudeSettingsError.notJSONObject) {
        try ClaudeSettingsEditor.connect(into: Data([0xFF, 0xFE, 0x00, 0x9F]), helperPath: helper, socketPath: socket)
    }
}

@Test func commasAndBracketsInsideStringsAreNotMistakenForATrailingComma() throws {
    let tricky = json("{ \"note\": \"a,} b,] \\\" ,}\", \"list\": [ \"x,\", \"y\" ] ,\n \"model\": \"opus\" }")
    let output = try object(ClaudeSettingsEditor.connect(into: tricky, helperPath: helper, socketPath: socket))
    #expect(output["note"] as? String == "a,} b,] \" ,}")
    #expect(output["list"] as? [String] == ["x,", "y"])
    #expect(output["model"] as? String == "opus")
    #expect(markedEntries(output).count == 6)
}

@Test func aFileWhoseHooksHaveAnUnexpectedShapeIsNeverRewrittenAndThrows() throws {
    let odd = [
        "{\"hooks\": []}",
        "{\"hooks\": \"x\"}",
        "{\"hooks\": null}",
        "{\"hooks\": 3}",
        "{\"hooks\": {\"Stop\": {\"hooks\": []}}}",
        "{\"hooks\": {\"Stop\": \"echo hi\"}}",
        "{\"hooks\": {\"SessionEnd\": null}}",
        "{\"hooks\": {\"Unrelated\": 7}}",
    ]
    for text in odd {
        let data = json(text)
        #expect(throws: ClaudeSettingsError.unexpectedShape, "connect: \(text)") {
            try ClaudeSettingsEditor.connect(into: data, helperPath: helper, socketPath: socket)
        }
        #expect(throws: ClaudeSettingsError.unexpectedShape, "disconnect: \(text)") {
            try ClaudeSettingsEditor.disconnect(from: data)
        }
        #expect(!ClaudeSettingsEditor.isConnected(data, helperPath: helper), "isConnected: \(text)")
        #expect(!ClaudeSettingsEditor.hasManagedEntries(data), "hasManagedEntries: \(text)")
    }
}

// MARK: Disconnect

@Test func disconnectRemovesOnlyMarkedEntriesAndLeavesAnEmptyHooksKeyOutIfItEmptied() throws {
    // The person had only unrelated keys: connecting and disconnecting leaves no `hooks` key at all, not an empty one.
    let plain = json("{ \"model\": \"opus\", \"env\": { \"A\": \"1\" } }")
    let connectedPlain = try ClaudeSettingsEditor.connect(into: plain, helperPath: helper, socketPath: socket)
    let backPlain = try ClaudeSettingsEditor.disconnect(from: connectedPlain)
    let backPlainObject = try object(backPlain)
    #expect(backPlainObject["hooks"] == nil)
    #expect(backPlainObject as NSDictionary == (try object(plain)) as NSDictionary)

    // Connecting into a file that has only our hooks and disconnecting leaves `{}`.
    let onlyOurs = try ClaudeSettingsEditor.disconnect(from: ClaudeSettingsEditor.connect(into: nil, helperPath: helper, socketPath: socket))
    #expect(try object(onlyOurs).isEmpty)
    #expect(text(onlyOurs) == "{}\n")

    // The person had hooks: they stay exactly, and an event that held only ours disappears.
    let connected = try ClaudeSettingsEditor.connect(into: personsSettings, helperPath: helper, socketPath: socket)
    #expect(ClaudeSettingsEditor.hasManagedEntries(connected))
    let back = try object(ClaudeSettingsEditor.disconnect(from: connected))
    #expect(back as NSDictionary == (try object(personsSettings)) as NSDictionary, "back to the person's file, as JSON values")
    #expect(markedEntries(back).isEmpty)
    let hooks = try #require(back["hooks"] as? [String: Any])
    #expect(Set(hooks.keys) == ["Stop", "PreToolUse", "Notification"], "the events that were only ours are gone")
    #expect(groups(back, "Stop").count == 1)
}

@Test func disconnectOnAFileIslandNeverTouchedChangesNothingAndDoesNotThrow() throws {
    let untouched = [
        personsSettings,
        json("{\"model\":\"opus\"}"),
        json("{ \"hooks\": {} }"),
        // An odd but valid hooks file of the person's: an empty group and an empty event stay as they are.
        json("{\"hooks\":{\"Stop\":[],\"SessionEnd\":[{\"hooks\":[]}],\"PostToolUse\":[7,{\"matcher\":\"x\"}]}}"),
        // A look-alike is not the marker.
        json("{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"/bin/x --managed-by-island-not\"}]}]}}"),
    ]
    for data in untouched {
        let result = try ClaudeSettingsEditor.disconnect(from: data)
        #expect(result == data, "the very same bytes come back")
        #expect(!ClaudeSettingsEditor.hasManagedEntries(data))
        #expect(!ClaudeSettingsEditor.isConnected(data, helperPath: helper))
    }
}

@Test func aPersonsOwnHookOnTheSameEventSurvivesConnectAndDisconnect() throws {
    let settings = json("""
    { "hooks": {
        "PermissionRequest": [ { "hooks": [ { "type": "command", "command": "/opt/me/approve.sh", "timeout": 30 } ] } ],
        "PostToolUse": [ { "matcher": "Edit|Write", "hooks": [ { "type": "command", "command": "/opt/me/format.sh" } ] } ]
    } }
    """)
    let connected = try object(ClaudeSettingsEditor.connect(into: settings, helperPath: helper, socketPath: socket))
    #expect(entries(connected, "PermissionRequest").first?["command"] as? String == "/opt/me/approve.sh", "theirs first")
    #expect(entries(connected, "PermissionRequest").count == 2)
    #expect(entries(connected, "PostToolUse").first?["command"] as? String == "/opt/me/format.sh")

    // A marked hook that shares a group with the person's own hook: only the marked object goes, the group stays.
    var shared = connected
    var hooks = try #require(shared["hooks"] as? [String: Any])
    var permissionGroups = try #require(hooks["PermissionRequest"] as? [[String: Any]])
    let ours = try #require(permissionGroups.removeLast()["hooks"] as? [[String: Any]])
    var first = permissionGroups[0]
    first["hooks"] = (first["hooks"] as? [[String: Any]] ?? []) + ours
    permissionGroups[0] = first
    hooks["PermissionRequest"] = permissionGroups
    shared["hooks"] = hooks
    let sharedData = try JSONSerialization.data(withJSONObject: shared)
    #expect(ClaudeSettingsEditor.hasManagedEntries(sharedData))
    let afterShared = try object(ClaudeSettingsEditor.disconnect(from: sharedData))
    #expect(groups(afterShared, "PermissionRequest").count == 1)
    #expect(entries(afterShared, "PermissionRequest").map { $0["command"] as? String } == ["/opt/me/approve.sh"])
    #expect(entries(afterShared, "PermissionRequest").first?["timeout"] as? Int == 30)

    // The plain round trip.
    let back = try object(ClaudeSettingsEditor.disconnect(from: ClaudeSettingsEditor.connect(into: settings, helperPath: helper, socketPath: socket)))
    #expect(back as NSDictionary == (try object(settings)) as NSDictionary)
}

// MARK: Commands

@Test func theCommandsCarryTheSocketPathAndTheMarker() throws {
    let root = try object(ClaudeSettingsEditor.connect(into: nil, helperPath: helper, socketPath: socket))
    let base = "\(helper) --socket \(socket) --event"
    #expect(markedEntries(root, "PermissionRequest").first?["command"] as? String
            == "\(base) PermissionRequest --blocking --timeout 600 \(marker)")
    for event in sixEvents.dropFirst() {
        let command = try #require(markedEntries(root, event).first?["command"] as? String)
        #expect(command == "\(base) \(event) \(marker)", "\(event): no --blocking and no --timeout")
    }

    // Each command is what the helper's own parser accepts, with the values the hook needs.
    for item in markedEntries(root) {
        let command = try #require(item.entry["command"] as? String)
        let words = try #require(ClaudeSettingsEditor.shellWords(command))
        let options = try #require(AgentHookRunner.Options(Array(words.dropFirst())), "\(item.event): the helper accepts it")
        #expect(words.first == helper)
        #expect(options.socket == socket)
        #expect(options.event == item.event)
        #expect(options.blocking == (item.event == "PermissionRequest"))
        #expect(options.timeoutSeconds == 600)
    }
}

@Test func everyArgumentIsShellQuotedSoAwkwardPathsReachTheHelperWhole() throws {
    let awkwardHelper = "/Users/Jo Doe/it's here/$HOME and `whoami`/Island \"two\".app/island-hook"
    let awkwardSocket = "/tmp/a b/it's \"q\" $(id) `y`; z & *? ~ \\ \u{00E9}\nnext.sock"
    let root = try object(ClaudeSettingsEditor.connect(into: nil, helperPath: awkwardHelper, socketPath: awkwardSocket))

    for item in markedEntries(root) {
        let command = try #require(item.entry["command"] as? String)
        // Our own reading, and the helper's parser on top of it.
        let words = try #require(ClaudeSettingsEditor.shellWords(command))
        #expect(words.first == awkwardHelper)
        let options = try #require(AgentHookRunner.Options(Array(words.dropFirst())))
        #expect(options.socket == awkwardSocket)
        #expect(options.event == item.event)
        // And two real shells, which must see exactly the same words and expand nothing.
        for shell in ["/bin/sh", "/bin/zsh"] where FileManager.default.isExecutableFile(atPath: shell) {
            let seen = try wordsAsAShellReadsThem(command, shell: shell)
            #expect(seen == words, "\(shell) reads \(item.event)'s command as intended")
        }
    }
    #expect(ClaudeSettingsEditor.isConnected(try ClaudeSettingsEditor.connect(into: nil, helperPath: awkwardHelper, socketPath: awkwardSocket),
                                             helperPath: awkwardHelper))
    // A plain word is left bare, anything else is single-quoted with the standard escape for a quote inside.
    #expect(ClaudeSettingsEditor.shellQuote("--socket") == "--socket")
    #expect(ClaudeSettingsEditor.shellQuote("/usr/local/bin/island-hook") == "/usr/local/bin/island-hook")
    #expect(ClaudeSettingsEditor.shellQuote("a b") == "'a b'")
    #expect(ClaudeSettingsEditor.shellQuote("it's") == "'it'\\''s'")
    #expect(ClaudeSettingsEditor.shellQuote("") == "''")
    #expect(ClaudeSettingsEditor.shellQuote("$x") == "'$x'")
}

@Test func theShellWordReaderHandlesQuotesAndRefusesBrokenOnes() {
    #expect(ClaudeSettingsEditor.shellWords("a  'b c' \"d\\\" e\" f\\ g h'i'j") == ["a", "b c", "d\" e", "f g", "hij"])
    #expect(ClaudeSettingsEditor.shellWords("") == [])
    #expect(ClaudeSettingsEditor.shellWords("''") == [""])
    #expect(ClaudeSettingsEditor.shellWords("a 'unterminated") == nil)
    #expect(ClaudeSettingsEditor.shellWords("a \"unterminated") == nil)
}

// MARK: Telling Island's entries from the person's

@Test func aQuoteFollowedByACombiningOrJoiningScalarIsStillEscaped() throws {
    // A quote with an accent, a zero-width joiner or an emoji selector after it is one "character" to Swift, but it is still
    // a quote to the shell. Escaped as text it would leave the quotes unbalanced and let the rest of the path run as commands.
    for extra in ["\u{0301}", "\u{200D}", "\u{FE0F}", "\u{0308}", "\u{200C}"] {
        let awkward = "a'\(extra)b"
        let quoted = ClaudeSettingsEditor.shellQuote(awkward)
        #expect(quoted.unicodeScalars.elementsEqual("'a'\\''\(extra)b'".unicodeScalars), "U+\(String(extra.unicodeScalars.first!.value, radix: 16)): \(quoted)")
        #expect(ClaudeSettingsEditor.shellWords(quoted) == [awkward])

        // Run for real. One path at a time tries to break out of its quotes and touch a file: first the socket, then the helper.
        // The file must never appear.
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("island-quote-probe-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: marker) }
        let payload = "/x'\(extra); touch \(marker); echo '"
        for (awkwardHelper, awkwardSocket) in [(helper, payload), (payload + "/island-hook", socket)] {
            let root = try object(ClaudeSettingsEditor.connect(into: nil, helperPath: awkwardHelper, socketPath: awkwardSocket))
            for item in markedEntries(root) {
                let command = try #require(item.entry["command"] as? String)
                let words = try #require(ClaudeSettingsEditor.shellWords(command), "\(item.event): the quotes are balanced")
                #expect(words.first == awkwardHelper)
                #expect(AgentHookRunner.Options(Array(words.dropFirst()))?.socket == awkwardSocket)
                for shell in ["/bin/sh", "/bin/zsh"] where FileManager.default.isExecutableFile(atPath: shell) {
                    let seen = try wordsAsAShellReadsThem(command, shell: shell)
                    #expect(seen == words, "\(shell) reads \(item.event)'s command as intended")
                    #expect(!FileManager.default.fileExists(atPath: marker), "\(shell) ran part of a path as a command")
                    try? FileManager.default.removeItem(atPath: marker)
                }
            }
            // And Island finds its own entries again: Disconnect takes them out, Connect does not double them.
            let data = try JSONSerialization.data(withJSONObject: root)
            #expect(ClaudeSettingsEditor.hasManagedEntries(data))
            #expect(ClaudeSettingsEditor.isConnected(data, helperPath: awkwardHelper))
            #expect(try object(ClaudeSettingsEditor.disconnect(from: data)).isEmpty)
            let again = try object(ClaudeSettingsEditor.connect(into: data, helperPath: awkwardHelper, socketPath: awkwardSocket))
            #expect(markedEntries(again).count == 6)
        }
    }
}

@Test func aMarkedEntryWhoseQuotesDoNotBalanceIsStillIslandsToDisconnect() throws {
    // A command that cannot be read as shell words is still Island's when the marker is a whole whitespace-separated word.
    let broken = "/bin/x 'unterminated --managed-by-island"
    let data = json("""
    { "hooks": { "Stop": [ { "hooks": [
        { "type": "command", "command": "\(broken)" },
        { "type": "command", "command": "/bin/mine" } ] } ] } }
    """)
    #expect(ClaudeSettingsEditor.shellWords(broken) == nil)
    #expect(ClaudeSettingsEditor.hasManagedEntries(data))
    let after = try object(ClaudeSettingsEditor.disconnect(from: data))
    #expect(entries(after, "Stop").map { $0["command"] as? String } == ["/bin/mine"])
    let connected = try object(ClaudeSettingsEditor.connect(into: data, helperPath: helper, socketPath: socket))
    #expect(markedEntries(connected).count == 6, "the broken entry was replaced, not kept beside the new ones")
    #expect(entries(connected, "Stop").first?["command"] as? String == "/bin/mine")

    // A look-alike is not the marker even then, and a marker glued to other characters is not a whole word.
    for command in ["/bin/x 'unterminated --managed-by-island-not", "/bin/x 'unterminated x--managed-by-island",
                    "/bin/x 'unterminated --managed-by-island\u{0301}"] {
        let other = try JSONSerialization.data(withJSONObject: ["hooks": ["Stop": [["hooks": [["type": "command", "command": command]]]]]])
        #expect(!ClaudeSettingsEditor.hasManagedEntries(other), "\(command)")
        #expect(try ClaudeSettingsEditor.disconnect(from: other) == other)
    }
}

@Test func aFileWithARepeatedKeyIsNeverRewrittenAndThrows() throws {
    // Foundation keeps the first value of a repeated key, Claude Code's JSON.parse the last: rewriting would change what it reads.
    let repeated = [
        "{\"a\": 1, \"a\": 2}",
        "{\"permissions\": {\"allow\": [\"x\"]}, \"model\": \"m\", \"permissions\": {\"deny\": [\"Bash(rm:*)\"]}}",
        "{\"hooks\": {\"Stop\": [], \"Stop\": []}}",
        "{\"env\": {\"A\": \"1\", \"B\": {\"c\": 1, \"c\": 2}}}",
        "{\"list\": [1, {\"k\": 1, \"k\": 2}]}",
        "{\"hooks\": {\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"x\", \"type\": \"command\"}]}]}}",
        "{\"a\": 1, \"\\u0061\": 2}",                        // the same key, one of them escaped
        "{\"a\\/b\": 1, \"a/b\": 2}",
        "{\"\u{1F600}\": 1, \"\\ud83d\\ude00\": 2}",          // a surrogate pair is the same character
        "{\"caf\u{E9}\": 1, \"cafe\u{301}\": 2}",                // one key to Swift and Foundation's bridging
        "\u{FEFF}{\"a\": 1, \"a\": 1}",
        "{\"a\": 1,\n\t\"b\": {},\r\n\"a\" : 3}",
    ]
    for text in repeated {
        let data = json(text)
        #expect(throws: ClaudeSettingsError.duplicateKeys, "connect: \(text)") {
            try ClaudeSettingsEditor.connect(into: data, helperPath: helper, socketPath: socket)
        }
        #expect(throws: ClaudeSettingsError.duplicateKeys, "disconnect: \(text)") {
            try ClaudeSettingsEditor.disconnect(from: data)
        }
        #expect(!ClaudeSettingsEditor.isConnected(data, helperPath: helper), "isConnected never throws: \(text)")
        #expect(!ClaudeSettingsEditor.hasManagedEntries(data), "hasManagedEntries never throws: \(text)")
    }
}

@Test func aUTF16FileIsNotEditedSoARepeatedKeyCannotHideInOne() throws {
    // Foundation reads UTF-16, Claude Code does not, and the scan for repeated keys reads bytes: such a file is refused whole.
    for text in ["{\"a\": 1, \"a\": 2}", "{\"a\": 1}"] {
        let data = try #require(text.data(using: .utf16))
        #expect(throws: ClaudeSettingsError.notJSONObject) {
            try ClaudeSettingsEditor.connect(into: data, helperPath: helper, socketPath: socket)
        }
        #expect(throws: ClaudeSettingsError.notJSONObject) { try ClaudeSettingsEditor.disconnect(from: data) }
        #expect(!ClaudeSettingsEditor.hasManagedEntries(data))
    }
}

@Test func theSameKeyInDifferentObjectsOrAsAValueIsFine() throws {
    let fine = json("""
    { "a": { "x": 1 }, "b": { "x": 2 }, "c": [ { "x": 1 }, { "x": 2 } ],
      "value": "a", "looksLikeKeys": "\\"a\\": 1, \\"a\\": 2", "nested": { "a": { "a": { "a": 1 } } },
      "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "c" } ] }, { "hooks": [ { "type": "command", "command": "d" } ] } ],
                 "Notification": [ { "hooks": [ { "type": "command", "command": "c" } ] } ] },
      "A": 1, "caf\\u00e9": 1, "cafe": 2 }
    """)
    let before = try object(fine)
    let after = try object(ClaudeSettingsEditor.connect(into: fine, helperPath: helper, socketPath: socket))
    #expect(withoutHooks(after) == withoutHooks(before))
    #expect(markedEntries(after).count == 6)
    #expect(try object(ClaudeSettingsEditor.disconnect(from: ClaudeSettingsEditor.connect(into: fine, helperPath: helper, socketPath: socket))) as NSDictionary
            == before as NSDictionary)
}

@Test func aFileWithManyDistinctKeysIsAccepted() throws {
    var members = (0..<2_000).map { "\"key\($0)\": \($0)" }
    members.append("\"nested\": { " + (0..<500).map { "\"key\($0)\": \"v\($0)\"" }.joined(separator: ", ") + " }")
    let big = json("{ " + members.joined(separator: ",\n") + " }")
    let after = try object(ClaudeSettingsEditor.connect(into: big, helperPath: helper, socketPath: socket))
    #expect(after.count == 2_002)
    #expect(markedEntries(after).count == 6)
}

@Test func hasManagedEntriesStaysTrueForAMovedHelperWhileIsConnectedTurnsFalse() throws {
    let moved = "/Users/jo/Applications/Island.app/Contents/Helpers/island-hook"
    let connected = try ClaudeSettingsEditor.connect(into: personsSettings, helperPath: helper, socketPath: socket)
    #expect(ClaudeSettingsEditor.isConnected(connected, helperPath: helper))
    #expect(ClaudeSettingsEditor.hasManagedEntries(connected))

    // The app moved: the entries are still Island's but no longer point at this helper, so the controller can offer a repair.
    #expect(!ClaudeSettingsEditor.isConnected(connected, helperPath: moved))
    #expect(ClaudeSettingsEditor.hasManagedEntries(connected))
    // A helper whose path only starts the same is not the same helper.
    #expect(!ClaudeSettingsEditor.isConnected(connected, helperPath: helper + "-old"))
    #expect(!ClaudeSettingsEditor.isConnected(connected, helperPath: String(helper.dropLast())))

    // Repaired for the new place it is connected again and holds no entry for the old one.
    let repaired = try ClaudeSettingsEditor.connect(into: connected, helperPath: moved, socketPath: socket)
    #expect(ClaudeSettingsEditor.isConnected(repaired, helperPath: moved))
    #expect(!ClaudeSettingsEditor.isConnected(repaired, helperPath: helper))

    // Never connected: neither is true.
    #expect(!ClaudeSettingsEditor.isConnected(personsSettings, helperPath: helper))
    #expect(!ClaudeSettingsEditor.hasManagedEntries(personsSettings))
    #expect(!ClaudeSettingsEditor.isConnected(nil, helperPath: helper))
    #expect(!ClaudeSettingsEditor.hasManagedEntries(nil))
}

@Test func isConnectedNeedsAllSixEventsWithTheRightFlags() throws {
    let connected = try object(ClaudeSettingsEditor.connect(into: nil, helperPath: helper, socketPath: socket))
    func data(changing change: (inout [String: Any]) -> Void) throws -> Data {
        var copy = connected
        change(&copy)
        return try JSONSerialization.data(withJSONObject: copy)
    }
    func edit(_ event: String, _ change: @escaping (inout [String: Any]) -> Void) throws -> Data {
        try data { root in
            var hooks = root["hooks"] as? [String: Any] ?? [:]
            var groups = hooks[event] as? [[String: Any]] ?? []
            var inner = groups[0]["hooks"] as? [[String: Any]] ?? []
            change(&inner[0])
            groups[0]["hooks"] = inner
            hooks[event] = groups
            root["hooks"] = hooks
        }
    }
    #expect(ClaudeSettingsEditor.isConnected(try data { _ in }, helperPath: helper))

    // One of the six gone.
    for event in sixEvents {
        let missing = try data { root in
            var hooks = root["hooks"] as? [String: Any] ?? [:]
            hooks.removeValue(forKey: event)
            root["hooks"] = hooks
        }
        #expect(!ClaudeSettingsEditor.isConnected(missing, helperPath: helper), "without \(event)")
        #expect(ClaudeSettingsEditor.hasManagedEntries(missing))
    }
    // The permission hook must wait: with --blocking, --timeout 600, the hook timeout 600 and no async.
    #expect(!ClaudeSettingsEditor.isConnected(try edit("PermissionRequest") { $0["async"] = true }, helperPath: helper))
    #expect(!ClaudeSettingsEditor.isConnected(try edit("PermissionRequest") { $0["timeout"] = 30 }, helperPath: helper))
    #expect(!ClaudeSettingsEditor.isConnected(try edit("PermissionRequest") { $0.removeValue(forKey: "timeout") }, helperPath: helper))
    let noBlocking = "\(helper) --socket \(socket) --event PermissionRequest --timeout 600 \(marker)"
    #expect(!ClaudeSettingsEditor.isConnected(try edit("PermissionRequest") { $0["command"] = noBlocking }, helperPath: helper))
    let shortTimeout = "\(helper) --socket \(socket) --event PermissionRequest --blocking --timeout 60 \(marker)"
    #expect(!ClaudeSettingsEditor.isConnected(try edit("PermissionRequest") { $0["command"] = shortTimeout }, helperPath: helper))
    // A reporting hook must not wait: async true and no --blocking.
    #expect(!ClaudeSettingsEditor.isConnected(try edit("Stop") { $0.removeValue(forKey: "async") }, helperPath: helper))
    let blockingStop = "\(helper) --socket \(socket) --event Stop --blocking --timeout 600 \(marker)"
    #expect(!ClaudeSettingsEditor.isConnected(try edit("Stop") { $0["command"] = blockingStop }, helperPath: helper))
    // An entry on one event that names another event's hook is not that event's hook.
    let wrongEvent = "\(helper) --socket \(socket) --event SessionEnd \(marker)"
    #expect(!ClaudeSettingsEditor.isConnected(try edit("Stop") { $0["command"] = wrongEvent }, helperPath: helper))
    // No marker, no entry of Island's.
    let unmarked = "\(helper) --socket \(socket) --event Stop"
    #expect(!ClaudeSettingsEditor.isConnected(try edit("Stop") { $0["command"] = unmarked }, helperPath: helper))
}

// MARK: Preview

@Test func theConnectPreviewNamesEachEventAndEndsWithTheSafetySentence() {
    let preview = ClaudeSettingsEditor.preview(helperPath: helper, socketPath: socket)
    for event in sixEvents { #expect(preview.contains(event), "names \(event)") }
    #expect(!preview.contains("Notification") && !preview.contains("PreToolUse"))
    #expect(preview.contains(helper))
    #expect(preview.contains(socket))
    #expect(preview.hasSuffix("Nothing else in the file is changed, and a backup is made first."))
    #expect(!preview.contains("{") && !preview.contains("\"type\""), "plain words, not a JSON dump")
    #expect(preview.contains("600") || preview.contains("10 minutes"), "says how long the permission hook may wait")
}

// MARK: Location

@Test func settingsURLHonoursClaudeConfigDirAndATestCopyNeverReturnsTheRealOne() {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let realDefault = home.appendingPathComponent(".claude", isDirectory: true).appendingPathComponent("settings.json").standardizedFileURL.path
    let support = URL(fileURLWithPath: "/tmp/island-test-support/Agents", isDirectory: true)
    func url(_ environment: [String: String], support: URL? = support, testCopy: Bool = false) -> String {
        ClaudeSettingsLocation.settingsURL(environment: environment, supportDirectory: support, isTestCopy: testCopy).standardizedFileURL.path
    }

    // No variable, an empty one: the real home's default.
    #expect(url([:]) == realDefault)
    #expect(url(["CLAUDE_CONFIG_DIR": ""]) == realDefault)
    #expect(url(["HOME": "/somewhere/else"]) == realDefault, "the real home directory, not the HOME variable")
    #expect(url([:], support: nil) == realDefault, "a normal run does not need a support folder")

    // CLAUDE_CONFIG_DIR wins, and a leading ~ means the real home.
    #expect(url(["CLAUDE_CONFIG_DIR": "/tmp/claude-config-x"]) == "/tmp/claude-config-x/settings.json")
    #expect(url(["CLAUDE_CONFIG_DIR": "/tmp/claude config y/"]) == "/tmp/claude config y/settings.json")
    #expect(url(["CLAUDE_CONFIG_DIR": "~/alt-claude"]) == home.appendingPathComponent("alt-claude").appendingPathComponent("settings.json").standardizedFileURL.path)
    #expect(url(["CLAUDE_CONFIG_DIR": "~"]) == home.appendingPathComponent("settings.json").standardizedFileURL.path)

    // A test copy lives in its own support folder, whatever the environment says, and is never the real file.
    let copy = "/tmp/island-test-support/Agents/claude-test-settings.json"
    #expect(url([:], testCopy: true) == copy)
    #expect(url(["CLAUDE_CONFIG_DIR": "/tmp/claude-config-x"], testCopy: true) == copy)
    #expect(url(["CLAUDE_CONFIG_DIR": "~/.claude"], testCopy: true) == copy)
    #expect(url([:], testCopy: true) != realDefault)

    // A test copy without a support folder still never gets the real one: a file in a temp folder.
    for environment in [[:], ["CLAUDE_CONFIG_DIR": "~/.claude"], ["CLAUDE_CONFIG_DIR": "/tmp/claude-config-x"]] {
        let orphan = url(environment, support: nil, testCopy: true)
        #expect(orphan != realDefault)
        #expect(!orphan.hasPrefix(home.appendingPathComponent(".claude").path))
        #expect(orphan != "/tmp/claude-config-x/settings.json")
        #expect(orphan.hasSuffix("/claude-test-settings.json"))
        #expect(orphan.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path)
                || orphan.hasPrefix(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path))
    }
}

/// A GUI app's working folder is `/`: a relative CLAUDE_CONFIG_DIR would send Connect to `/rel/dir`. Only an absolute path (after
/// `~` or `~/` is the home folder) is honoured; anything else is as if it were not set.
@Test func aClaudeConfigDirThatIsNotAnAbsolutePathIsTreatedAsUnset() {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let realDefault = home.appendingPathComponent(".claude", isDirectory: true).appendingPathComponent("settings.json").standardizedFileURL.path
    func url(_ value: String, testCopy: Bool = false) -> String {
        ClaudeSettingsLocation.settingsURL(environment: ["CLAUDE_CONFIG_DIR": value],
                                           supportDirectory: URL(fileURLWithPath: "/tmp/island-test-support", isDirectory: true),
                                           isTestCopy: testCopy).standardizedFileURL.path
    }
    // Honoured: an absolute path, and ~ or ~/x in the real home.
    #expect(url("/tmp/claude-config-x") == "/tmp/claude-config-x/settings.json")
    #expect(url("~") == home.appendingPathComponent("settings.json").standardizedFileURL.path)
    #expect(url("~/x") == home.appendingPathComponent("x").appendingPathComponent("settings.json").standardizedFileURL.path)
    // Ignored (the default): relative paths, another user's home, nothing at all.
    for value in ["rel/dir", "rel", "./claude", "../claude", "~bob/x", "~bob", "", " /tmp/claude-config-x"] {
        #expect(url(value) == realDefault, "\(value.debugDescription) gives \(url(value))")
        #expect(!url(value).hasPrefix("/rel") && !url(value).contains("~"), "\(value.debugDescription)")
    }
    // A test copy is unaffected: always its own file.
    for value in ["rel/dir", "~bob/x", "/tmp/claude-config-x", "~/x"] {
        #expect(url(value, testCopy: true) == "/tmp/island-test-support/claude-test-settings.json", "\(value.debugDescription)")
    }
}

// MARK: Backup

@Test func backupWritesACopyBesideTheOriginalWithoutOverwritingAnEarlierBackup() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let settings = folder.appendingPathComponent("settings.json")
    try personsSettings.write(to: settings)

    // 2026-11-20 08:09:10 UTC.
    let moment = Date(timeIntervalSince1970: 1_795_162_150)
    let first = try #require(try ClaudeSettingsLocation.backup(settings, now: moment))
    #expect(first.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL, "beside the original")
    #expect(first.lastPathComponent == "settings.json.island-backup-20261120-080910")
    #expect(try Data(contentsOf: first) == personsSettings)
    #expect(try Data(contentsOf: settings) == personsSettings, "the original is untouched")

    // The settings change, and a second backup in the same second must not replace the first.
    let changed = json("{\"model\":\"sonnet\"}")
    try changed.write(to: settings)
    let second = try #require(try ClaudeSettingsLocation.backup(settings, now: moment))
    #expect(second.lastPathComponent == "settings.json.island-backup-20261120-080910-2")
    #expect(try Data(contentsOf: second) == changed)
    #expect(try Data(contentsOf: first) == personsSettings, "the earlier backup is as it was")
    let third = try #require(try ClaudeSettingsLocation.backup(settings, now: moment))
    #expect(third.lastPathComponent == "settings.json.island-backup-20261120-080910-3")

    // A file that already sits where the next backup would go is not taken over either.
    let squatter = folder.appendingPathComponent("settings.json.island-backup-20261120-080911")
    try json("someone else's").write(to: squatter)
    let later = try #require(try ClaudeSettingsLocation.backup(settings, now: moment.addingTimeInterval(1)))
    #expect(later.lastPathComponent == "settings.json.island-backup-20261120-080911-2")
    #expect(try Data(contentsOf: squatter) == json("someone else's"))

    // The real clock gives the same shape of name.
    let live = try #require(try ClaudeSettingsLocation.backup(settings))
    #expect(live.lastPathComponent.hasPrefix("settings.json.island-backup-"))
    let stamp = live.lastPathComponent.dropFirst("settings.json.island-backup-".count)
    #expect(stamp.count >= 15 && stamp.dropFirst(8).first == "-")
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)).count == 7, "the settings and six backups, nothing lost")
}

@Test func backupKeepsThePermissionsOfTheOriginal() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    for mode in [0o600, 0o640, 0o644, 0o400] {
        let settings = folder.appendingPathComponent("settings-\(String(mode, radix: 8)).json")
        try personsSettings.write(to: settings)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: settings.path)
        let copy = try #require(try ClaudeSettingsLocation.backup(settings))
        #expect(try permissions(of: copy) == mode, "mode \(String(mode, radix: 8)) is kept")
        #expect(try Data(contentsOf: copy) == personsSettings)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)   // so the folder can be removed
    }
}

@Test func backupOfAMissingFileIsNilAndOfAnUnreadableOneThrows() throws {
    let folder = try temporaryFolder()
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }
    let missing = folder.appendingPathComponent("not-there.json")
    #expect(try ClaudeSettingsLocation.backup(missing) == nil, "nothing to back up is not an error")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty, "and nothing is created")

    let locked = folder.appendingPathComponent("locked.json")
    try personsSettings.write(to: locked)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path) }
    if getuid() != 0 {
        #expect(throws: (any Error).self) { try ClaudeSettingsLocation.backup(locked) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["locked.json"], "no half-made backup is left")
    }

    // Where the file is a folder, there is nothing readable to back up either.
    let directory = folder.appendingPathComponent("a-folder.json", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    #expect(throws: (any Error).self) { try ClaudeSettingsLocation.backup(directory) }
}
