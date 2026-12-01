import Darwin
import Foundation

/// A settings file Island will not edit. In both cases the caller leaves the file exactly as it is.
public enum ClaudeSettingsError: Error, Equatable, Sendable {
    /// The file is not a JSON object (it does not parse, or it holds a list or a bare value).
    case notJSONObject
    /// It is a JSON object, but `hooks` is not an object or an event under it is not a list: not the shape Claude Code reads.
    case unexpectedShape
    /// An object in the file has the same key twice. Foundation keeps the first value and Claude Code's `JSON.parse` the last,
    /// so rewriting could change what Claude Code reads (a later `deny` list lost); the file is left as it is.
    case duplicateKeys
}

/// Adds Island's hooks to Claude Code's settings JSON and takes them out again. It only turns bytes into bytes; the controller
/// reads the file, calls `ClaudeSettingsLocation.backup`, and writes the result atomically.
///
/// The shape is the one real Claude Code 2.1.287 accepted (the spike results): `hooks.<EventName>` is a list of
/// `{ "matcher"?, "hooks": [ { "type": "command", "command", "timeout"?, "async"? } ] }`. Island writes no `matcher`: the
/// spike loaded and fired every one of these events without one, and without one a hook sees every tool.
///
/// What is Island's: a hook object whose `command` has the word `--managed-by-island` in it. Disconnect removes only those
/// (and a group or event or `hooks` they leave empty), and Connect starts by removing them, so a moved app or a new socket path
/// is repaired and nothing is ever doubled. The person's own hooks, other keys and values are carried over as JSON values.
///
/// The output is written with sorted keys, so the order of the keys the person had may change (the backup is made first).
/// Numbers keep their value but may be spelled differently (`1.0` comes back `1`). A file with comments or a trailing comma
/// does not parse, and a file with the same key twice in one object (at any depth, however the key is written) is not safe to
/// rewrite: Foundation keeps the FIRST value, Claude Code's `JSON.parse` the LAST. Island refuses both and never rewrites them.
///
/// Text is compared and searched by Unicode scalar, never by Swift `Character`: a quote followed by an accent or a joiner is
/// one `Character` but still a quote to the shell.
public enum ClaudeSettingsEditor {
    /// The word in every command line that says Island put the hook there.
    static let marker = "--managed-by-island"

    /// The hooks Connect installs. There is no `Notification` hook (it has no question text) and no `PreToolUse` hook (the
    /// question arrives in `PermissionRequest`). `blocking` is the one hook that waits for Island's answer; the rest only report.
    private static let managed: [(event: String, blocking: Bool)] = [
        ("PermissionRequest", true),
        ("PostToolUse", false),
        ("PostToolUseFailure", false),
        ("Stop", false),
        ("UserPromptSubmit", false),
        ("SessionEnd", false),
    ]

    // MARK: Connect and Disconnect

    /// The settings with Island's six hooks in them. `existing` is the file's bytes, or nil when there is no file; nothing or
    /// only whitespace starts from `{}`. Throws `ClaudeSettingsError` for a file that is not the shape Claude Code reads.
    public static func connect(into existing: Data?, helperPath: String, socketPath: String) throws -> Data {
        let (cleaned, _) = try removingManagedEntries(from: parse(existing))
        var root = cleaned
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for hook in managed {
            var groups = hooks[hook.event] as? [Any] ?? []
            groups.append(group(for: hook, helperPath: helperPath, socketPath: socketPath))
            hooks[hook.event] = groups
        }
        root["hooks"] = hooks
        return try encode(root)
    }

    /// The settings without anything Island added. A file with none of Island's entries comes back byte for byte, so
    /// disconnecting from a file Island never touched changes nothing. Throws like `connect`.
    public static func disconnect(from existing: Data) throws -> Data {
        let (cleaned, removed) = try removingManagedEntries(from: parse(existing))
        guard removed else { return existing }
        return try encode(cleaned)
    }

    /// True when each of the six events has Island's hook for this helper, written as Connect writes it: the command starts
    /// with this helper, carries the right flags for the event (the permission hook `--blocking --timeout 600` and a hook
    /// `timeout` of 600, a reporting hook neither and `async`), and has the marker. False for a file that cannot be read.
    public static func isConnected(_ existing: Data?, helperPath: String) -> Bool {
        guard let hooks = try? hooksObject(of: parse(existing)) else { return false }
        return managed.allSatisfy { hook in
            guard let groups = hooks[hook.event] as? [Any] else { return false }
            return groups.contains { group in
                hookObjects(in: group).contains { isCurrent($0, for: hook, helperPath: helperPath) }
            }
        }
    }

    /// True when any entry of Island's is in the file, whatever helper or socket it names. With `isConnected` false this means
    /// Island's entries are there but stale (the app moved), which Connect repairs. False for a file that cannot be read.
    public static func hasManagedEntries(_ existing: Data?) -> Bool {
        guard let hooks = try? hooksObject(of: parse(existing)) else { return false }
        return hooks.values.contains { value in
            (value as? [Any] ?? []).contains { group in hookObjects(in: group).contains(where: isManaged) }
        }
    }

    /// What Connect will do, in words, for the person to read before pressing the button.
    public static func preview(helperPath: String, socketPath: String) -> String {
        let minutes = AgentLimits.hookTimeoutSeconds / 60
        return """
        Island will add six hooks to Claude Code's settings. Each one runs this helper, which only talks to Island on this Mac:
        \(helperPath)
        It reaches Island through this socket:
        \(socketPath)

        - PermissionRequest: asks Island and waits up to \(minutes) minutes for your answer. Without one, Claude Code asks in the terminal as usual.
        - PostToolUse: tells Island a tool finished. Runs in the background.
        - PostToolUseFailure: tells Island a tool failed. Runs in the background.
        - Stop: tells Island the agent finished its turn. Runs in the background.
        - UserPromptSubmit: tells Island a prompt was sent. Runs in the background.
        - SessionEnd: tells Island the session ended. Runs in the background.

        Nothing else in the file is changed, and a backup is made first.
        """
    }

    // MARK: The entries

    /// The matcher group for one hook. It has no `matcher` (see the type's note).
    private static func group(for hook: (event: String, blocking: Bool), helperPath: String, socketPath: String) -> [String: Any] {
        var entry: [String: Any] = [
            "type": "command",
            "command": command(for: hook, helperPath: helperPath, socketPath: socketPath),
        ]
        if hook.blocking {
            entry["timeout"] = AgentLimits.hookTimeoutSeconds
        } else {
            entry["async"] = true
        }
        return ["hooks": [entry]]
    }

    /// `<helper> --socket <socket> --event <Event> [--blocking --timeout 600] --managed-by-island`, every argument quoted.
    static func command(for hook: (event: String, blocking: Bool), helperPath: String, socketPath: String) -> String {
        var words = [shellQuote(helperPath), "--socket", shellQuote(socketPath), "--event", shellQuote(hook.event)]
        if hook.blocking { words += ["--blocking", "--timeout", String(AgentLimits.hookTimeoutSeconds)] }
        words.append(marker)
        return words.joined(separator: " ")
    }

    /// Whether `entry` is exactly what Connect would write for `hook` with this helper (the socket is not compared).
    private static func isCurrent(_ entry: [String: Any], for hook: (event: String, blocking: Bool), helperPath: String) -> Bool {
        guard entry["type"] as? String == "command",
              let command = entry["command"] as? String,
              let words = shellWords(command), let first = words.first, sameScalars(first, helperPath),
              let options = CommandWords(Array(words.dropFirst())),
              options.marked, options.event == hook.event, options.blocking == hook.blocking,
              !(options.socket ?? "").isEmpty else { return false }
        if hook.blocking {
            return options.timeout == String(AgentLimits.hookTimeoutSeconds)
                && entry["timeout"] as? Int == AgentLimits.hookTimeoutSeconds
                && entry["async"] as? Bool != true
        }
        return options.timeout == nil && entry["async"] as? Bool == true
    }

    /// The arguments of one of Island's commands, read as strictly as the helper reads them.
    private struct CommandWords {
        var socket: String?
        var event: String?
        var blocking = false
        var timeout: String?
        var marked = false

        init?(_ words: [String]) {
            var index = 0
            while index < words.count {
                switch words[index] {
                case "--blocking": blocking = true; index += 1
                case "--managed-by-island": marked = true; index += 1
                case "--socket", "--event", "--timeout":
                    guard index + 1 < words.count else { return nil }
                    let value = words[index + 1]
                    switch words[index] {
                    case "--socket": socket = value
                    case "--event": event = value
                    default: timeout = value
                    }
                    index += 2
                default:
                    return nil
                }
            }
        }
    }

    /// The hook objects inside one matcher group (none for something that is not a group).
    private static func hookObjects(in group: Any) -> [[String: Any]] {
        ((group as? [String: Any])?["hooks"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    /// Whether the hook object is Island's: the marker is one whole word of its command. A command that cannot be read as shell
    /// words (a quote never closed) is read as words between spaces instead, so Disconnect can always take Island's entry out.
    private static func isManaged(_ entry: [String: Any]) -> Bool {
        guard let command = entry["command"] as? String else { return false }
        let words = shellWords(command) ?? spacedWords(command)
        return words.contains { sameScalars($0, marker) }
    }

    /// The pieces of `command` between white space (space, tab, newline, return), with no quote or backslash understood.
    private static func spacedWords(_ command: String) -> [String] {
        command.unicodeScalars
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
            .map { String(String.UnicodeScalarView($0)) }
    }

    /// Equal as Unicode scalars, which is how a shell and the file system see a name (Swift's `==` also treats an `e` with an
    /// accent in one scalar as equal to an `e` followed by an accent).
    private static func sameScalars(_ left: String, _ right: String) -> Bool {
        left.unicodeScalars.elementsEqual(right.unicodeScalars)
    }

    // MARK: Removing

    /// The settings with every hook object of Island's taken out, and whether there was any. Only what was emptied by a removal
    /// is dropped: a group, then its event, then `hooks`. An empty group or event the person had is theirs and stays.
    /// Throws when `hooks` or an event under it is not the shape Claude Code reads.
    private static func removingManagedEntries(from root: [String: Any]) throws -> (root: [String: Any], removed: Bool) {
        guard var hooks = try hooksObject(of: root), !hooks.isEmpty else { return (root, false) }
        var removedAny = false
        for (event, value) in hooks {
            guard let groups = value as? [Any] else { throw ClaudeSettingsError.unexpectedShape }
            var keptGroups: [Any] = []
            var removedHere = false
            for group in groups {
                guard var object = group as? [String: Any], let entries = object["hooks"] as? [Any] else {
                    keptGroups.append(group)
                    continue
                }
                let kept = entries.filter { ($0 as? [String: Any]).map { !isManaged($0) } ?? true }
                guard kept.count != entries.count else {
                    keptGroups.append(group)
                    continue
                }
                removedHere = true
                if !kept.isEmpty {
                    object["hooks"] = kept
                    keptGroups.append(object)
                }
            }
            guard removedHere else { continue }
            removedAny = true
            if keptGroups.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = keptGroups }
        }
        guard removedAny else { return (root, false) }
        var result = root
        if hooks.isEmpty { result.removeValue(forKey: "hooks") } else { result["hooks"] = hooks }
        return (result, true)
    }

    /// The `hooks` object, nil when there is none. Throws `.unexpectedShape` when it is something else, or when an event
    /// under it is not a list, so a file of the wrong shape is refused whole before anything is changed.
    private static func hooksObject(of root: [String: Any]) throws -> [String: Any]? {
        guard let raw = root["hooks"] else { return nil }
        guard let hooks = raw as? [String: Any], hooks.values.allSatisfy({ $0 is [Any] }) else {
            throw ClaudeSettingsError.unexpectedShape
        }
        return hooks
    }

    // MARK: JSON in and out

    /// The top-level object. No data, or only whitespace, is an empty object; anything else must be one JSON object.
    private static func parse(_ data: Data?) throws -> [String: Any] {
        guard let data, !data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) else { return [:] }
        // A NUL byte cannot be in UTF-8 JSON, only in a UTF-16 or UTF-32 file, which Claude Code does not read and the scan
        // for repeated keys below does not understand.
        guard !data.contains(0), !hasTrailingComma(data),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeSettingsError.notJSONObject
        }
        guard !hasRepeatedKey(data) else { throw ClaudeSettingsError.duplicateKeys }
        return object
    }

    /// Whether some object in valid JSON text has the same key twice, however each is written (`"a"` and `"\u0061"` are one key)
    /// and at any depth. The same key in two different objects is fine. Keys are compared as Swift strings, so an accented
    /// letter in one scalar and the same letter in two count as one key too: Foundation's bridging would merge them as well.
    private static func hasRepeatedKey(_ data: Data) -> Bool {
        struct Frame {
            var isObject: Bool
            var expectingKey = true
            var keys = Set<String>()
        }
        let bytes = [UInt8](data)
        var stack: [Frame] = []
        var index = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\""):
                guard let (text, next) = readString(bytes, from: index) else { return false }
                index = next
                if let top = stack.last, top.isObject, top.expectingKey {
                    guard stack[stack.count - 1].keys.insert(text).inserted else { return true }
                    stack[stack.count - 1].expectingKey = false
                }
                continue
            case UInt8(ascii: "{"):
                stack.append(Frame(isObject: true))
            case UInt8(ascii: "["):
                stack.append(Frame(isObject: false))
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if !stack.isEmpty { stack.removeLast() }
            case UInt8(ascii: ","):
                if let top = stack.last, top.isObject { stack[stack.count - 1].expectingKey = true }
            default:
                break
            }
            index += 1
        }
        return false
    }

    /// The string that starts at the quote at `start`, with its escapes read, and the index after its closing quote; nil for a
    /// string that is cut off or has an escape JSON does not have.
    private static func readString(_ bytes: [UInt8], from start: Int) -> (String, Int)? {
        var decoded: [UInt8] = []
        var index = start + 1
        func hex4(at position: Int) -> UInt32? {
            guard position + 4 <= bytes.count else { return nil }
            var value: UInt32 = 0
            for byte in bytes[position..<position + 4] {
                guard let digit = Character(UnicodeScalar(byte)).hexDigitValue else { return nil }
                value = value * 16 + UInt32(digit)
            }
            return value
        }
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") { return (String(decoding: decoded, as: UTF8.self), index + 1) }
            guard byte == UInt8(ascii: "\\") else {
                decoded.append(byte)
                index += 1
                continue
            }
            guard index + 1 < bytes.count else { return nil }
            switch bytes[index + 1] {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): decoded.append(bytes[index + 1])
            case UInt8(ascii: "b"): decoded.append(0x08)
            case UInt8(ascii: "f"): decoded.append(0x0C)
            case UInt8(ascii: "n"): decoded.append(0x0A)
            case UInt8(ascii: "r"): decoded.append(0x0D)
            case UInt8(ascii: "t"): decoded.append(0x09)
            case UInt8(ascii: "u"):
                guard var unit = hex4(at: index + 2) else { return nil }
                index += 6
                // A high surrogate followed by a low one (`\ud83d\ude00`) is one character.
                if (0xD800...0xDBFF).contains(unit), index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"),
                   bytes[index + 1] == UInt8(ascii: "u"), let low = hex4(at: index + 2), (0xDC00...0xDFFF).contains(low) {
                    unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                    index += 6
                }
                decoded += Array(String(Unicode.Scalar(unit).map(Character.init) ?? "\u{FFFD}").utf8)
                continue
            default: return nil
            }
            index += 2
        }
        return nil
    }

    /// A comma right before a closing bracket or brace, outside any string. JSON has none, but some versions of Foundation
    /// let one through; a file with one does not parse, whichever version of macOS this runs on, so it is never rewritten.
    private static func hasTrailingComma(_ data: Data) -> Bool {
        var inString = false
        var escaped = false
        var afterComma = false
        for byte in data {
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true; afterComma = false
            case UInt8(ascii: ","): afterComma = true
            case 0x20, 0x09, 0x0A, 0x0D: break
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if afterComma { return true }
            default: afterComma = false
            }
        }
        return false
    }

    private static func encode(_ root: [String: Any]) throws -> Data {
        // An empty object prints as two lines with nothing between them; `{}` is what a person writes.
        guard !root.isEmpty else { return Data("{}\n".utf8) }
        guard JSONSerialization.isValidJSONObject(root),
              var data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { throw ClaudeSettingsError.unexpectedShape }
        data.append(UInt8(ascii: "\n"))
        return data
    }

    // MARK: Shell words

    /// One argument for a shell command line: a plain word as it is, anything else in single quotes with each single quote
    /// written `'\''`. Nothing inside single quotes is expanded by `sh`, `bash` or `zsh`.
    static func shellQuote(_ word: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./:@+,")
        if !word.isEmpty, word.unicodeScalars.allSatisfy(plain.contains) { return word }
        // By scalar: `replacingOccurrences` matches whole `Character`s, so a quote followed by an accent or a joiner would be
        // missed and would end the quoting for the shell.
        return "'" + word.unicodeScalars.map { $0 == "'" ? "'\\''" : String($0) }.joined() + "'"
    }

    /// The words of a command line as a POSIX shell reads them (quotes and backslashes, nothing is expanded); nil when a quote
    /// is not closed. Enough to read what `shellQuote` writes and to find the marker in a command the person wrote.
    static func shellWords(_ command: String) -> [String]? {
        var words: [String] = []
        var current = String.UnicodeScalarView()
        var inWord = false
        var scalars = command.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            switch scalar {
            case " ", "\t", "\n":
                if inWord { words.append(String(current)) }
                current = String.UnicodeScalarView()
                inWord = false
            case "'":
                inWord = true
                var closed = false
                while let next = scalars.next() {
                    if next == "'" { closed = true; break }
                    current.append(next)
                }
                if !closed { return nil }
            case "\"":
                inWord = true
                var closed = false
                while let next = scalars.next() {
                    if next == "\"" { closed = true; break }
                    guard next == "\\" else {
                        current.append(next)
                        continue
                    }
                    guard let escaped = scalars.next() else { return nil }
                    if "$`\"\\".unicodeScalars.contains(escaped) {
                        current.append(escaped)
                    } else if escaped != "\n" {
                        current.append("\\")
                        current.append(escaped)
                    }
                }
                if !closed { return nil }
            case "\\":
                guard let escaped = scalars.next() else { return nil }
                if escaped != "\n" {
                    current.append(escaped)
                    inWord = true
                }
            default:
                current.append(scalar)
                inWord = true
            }
        }
        if inWord { words.append(String(current)) }
        return words
    }
}

/// Where Claude Code's settings file is, and the copy made of it before Island changes it.
public enum ClaudeSettingsLocation {
    /// The file a test copy of Island works on, inside its own support folder.
    static let testCopyFileName = "claude-test-settings.json"

    /// The settings file Island edits. A test copy always gets its own `claude-test-settings.json` in `supportDirectory` (or in
    /// a temp folder when there is none), whatever the environment says: it can never be the real file. Otherwise
    /// `CLAUDE_CONFIG_DIR` (a leading `~` or `~/` is the home folder) holds `settings.json`, and with that unset, empty or not
    /// an absolute path the file is `~/.claude/settings.json` in the real home folder. It only builds the URL and touches no file.
    ///
    /// A relative value (`rel/dir`) would be read against Island's own working folder, which for an app opened from the Finder
    /// is `/`: Connect would then try to make `/rel/dir`. Another user's home (`~bob/x`) is not expanded here and is not
    /// absolute either. Both are treated as unset.
    public static func settingsURL(environment: [String: String], supportDirectory: URL?, isTestCopy: Bool) -> URL {
        if isTestCopy {
            let folder = supportDirectory
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("IslandTestCopy", isDirectory: true)
            return folder.appendingPathComponent(testCopyFileName, isDirectory: false)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let configured = environment["CLAUDE_CONFIG_DIR"] {
            let expanded = expandingTilde(configured, home: home)
            if expanded.unicodeScalars.first == "/" {
                return URL(fileURLWithPath: expanded, isDirectory: true).appendingPathComponent("settings.json", isDirectory: false)
            }
        }
        return home.appendingPathComponent(".claude", isDirectory: true).appendingPathComponent("settings.json", isDirectory: false)
    }

    private static func expandingTilde(_ path: String, home: URL) -> String {
        let scalars = path.unicodeScalars
        if scalars.elementsEqual("~".unicodeScalars) { return home.path }
        if scalars.starts(with: "~/".unicodeScalars) { return home.path + "/" + String(String.UnicodeScalarView(scalars.dropFirst(2))) }
        return path
    }

    /// Copies the file next to itself as `<name>.island-backup-yyyyMMdd-HHmmss` (UTC), with the file's permissions, and gives
    /// the copy's URL. A backup that is already there is never replaced: the new one gets `-2`, `-3`, and so on. nil when there
    /// is no file to back up. Throws when the file cannot be read or the copy cannot be written (and then leaves no copy).
    public static func backup(_ url: URL) throws -> URL? {
        try backup(url, now: Date())
    }

    static func backup(_ url: URL, now: Date) throws -> URL? {
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let data = try Data(contentsOf: url)
        let mode = info.st_mode & 0o7777

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = url.lastPathComponent + ".island-backup-" + formatter.string(from: now)

        let folder = url.deletingLastPathComponent()
        for attempt in 1...1000 {
            let copy = folder.appendingPathComponent(attempt == 1 ? name : "\(name)-\(attempt)", isDirectory: false)
            if try create(copy, with: data, mode: mode) { return copy }
        }
        throw POSIXError(.EEXIST)
    }

    /// Makes a new file holding `data` and returns true; false when something already has that name, which is left alone.
    private static func create(_ url: URL, with data: Data, mode: mode_t) throws -> Bool {
        // Created private and only then given the original's mode, so the copy is never more open than the original.
        let descriptor = url.withUnsafeFileSystemRepresentation { open($0!, O_WRONLY | O_CREAT | O_EXCL, 0o600) }
        guard descriptor >= 0 else {
            if errno == EEXIST { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var failure: Int32 = 0
        if fchmod(descriptor, mode) != 0 { failure = errno }
        if failure == 0 {
            data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        failure = errno
                        return
                    }
                    offset += written
                }
            }
        }
        close(descriptor)
        if failure != 0 {
            unlink(url.path)
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        return true
    }
}
