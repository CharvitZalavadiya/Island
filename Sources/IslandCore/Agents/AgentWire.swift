import Foundation

/// What the helper sends Island, one line of JSON. The hook's payload travels untouched as bytes (base64 inside the line).
public struct AgentWireMessage: Codable, Equatable, Sendable {
    /// The agent's own name for the event (`PermissionRequest`, `Stop`, ...).
    public var hookEvent: String
    public var payload: Data
    /// The terminal or editor the helper found among its parent processes.
    public var terminalBundleID: String?
    /// True when the helper waits for an answer on this connection.
    public var blocking: Bool
    public var timeoutSeconds: Int
    /// False for a run nobody sits at (`claude -p`), read by the helper from its own environment.
    public var attended: Bool

    public init(hookEvent: String, payload: Data, terminalBundleID: String? = nil, blocking: Bool, timeoutSeconds: Int, attended: Bool) {
        self.hookEvent = hookEvent
        self.payload = payload
        self.terminalBundleID = terminalBundleID
        self.blocking = blocking
        self.timeoutSeconds = timeoutSeconds
        self.attended = attended
    }
}

/// What Island sends back on the connection that carried the request.
public struct AgentWireReply: Codable, Equatable, Sendable {
    /// "allow", "deny", "answer" or "none" (no decision: the agent shows its own prompt).
    public var decision: String
    public var message: String?
    public var answer: String?

    public init(decision: String, message: String? = nil, answer: String? = nil) {
        self.decision = decision
        self.message = message
        self.answer = answer
    }
}

/// Newline-framed JSON: one message per line. A line that is garbled or too long is dropped (`nil`), never guessed at.
public enum AgentWire {
    /// One JSON object followed by exactly one newline. JSON escapes every newline inside a string, so there is none inside.
    /// Encoding the message types cannot fail; if it ever did, the result is a bare newline, which a reader drops as garbage.
    public static func encode<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(value) else { return Data([newline]) }
        line.append(newline)
        return line
    }

    /// The value on one line, with or without its newline. `nil` for a line over `AgentLimits.maxMessageBytes` (counted
    /// without the newline), for text that is not UTF-8 JSON (UTF-16 and UTF-32 included), and for JSON that is not a `T`.
    public static func decode<T: Decodable>(_ type: T.Type, from line: Data) -> T? {
        let body = line.last == newline ? line.dropLast() : line
        guard body.count <= AgentLimits.maxMessageBytes, !isNestedTooDeeply(body) else { return nil }
        return try? JSONDecoder().decode(T.self, from: body)
    }

    /// How many objects and arrays may sit inside each other. Real hook payloads are a handful deep; the JSON parsers recurse
    /// per level and a few hundred levels of objects overflow the stack of a worker thread, which is a crash, not an error.
    static let maxNesting = 100

    /// Whether `json` is not safe to hand to a parser: it nests deeper than `maxNesting` (a quick look at the brackets outside
    /// strings), or it holds a NUL byte. The parsers also read UTF-16 and UTF-32, where this scan of UTF-8 bytes would
    /// take part of a character for a quote and lose count of the brackets. UTF-8 JSON never holds a NUL byte, and every
    /// UTF-16 or UTF-32 document does, so a NUL byte refuses all of them. Both things are refused, never repaired.
    static func isNestedTooDeeply(_ json: Data) -> Bool {
        json.withUnsafeBytes { bytes in
            var depth = 0
            var inString = false
            var escaped = false
            for byte in bytes {
                if byte == 0 { return true }
                if inString {
                    if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
                    continue
                }
                switch byte {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                    if depth > maxNesting { return true }
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                default: break
                }
            }
            return false
        }
    }

    private static let newline = UInt8(ascii: "\n")
}
