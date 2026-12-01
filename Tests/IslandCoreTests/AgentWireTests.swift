import Foundation
import Testing
@testable import IslandCore

// The line the helper and Island send each other over the socket: one JSON object, one newline.

private let sampleMessage = AgentWireMessage(
    hookEvent: "PermissionRequest",
    payload: Data(#"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls\nwc -l"}}"#.utf8),
    terminalBundleID: "com.apple.Terminal",
    blocking: true,
    timeoutSeconds: 600,
    attended: true
)

private let newlineOnTheEnd = UInt8(ascii: "\n")

@Test func aMessageSurvivesTheTripThroughOneLine() throws {
    let line = AgentWire.encode(sampleMessage)
    let back = try #require(AgentWire.decode(AgentWireMessage.self, from: line))
    #expect(back == sampleMessage)
    #expect(back.payload == sampleMessage.payload, "the payload bytes come back exactly, newlines in the command included")

    let quiet = AgentWireMessage(hookEvent: "Stop", payload: Data(), terminalBundleID: nil, blocking: false, timeoutSeconds: 0, attended: false)
    #expect(AgentWire.decode(AgentWireMessage.self, from: AgentWire.encode(quiet)) == quiet, "no terminal, no payload, not attended")
}

@Test func everyKindOfReplySurvivesTheTripThroughOneLine() throws {
    let replies = [
        AgentWireReply(decision: "allow", message: nil, answer: nil),
        AgentWireReply(decision: "deny", message: "No: \"rm -rf /\"\nline two", answer: nil),
        AgentWireReply(decision: "answer", message: nil, answer: "Blue"),
        AgentWireReply(decision: "none", message: nil, answer: nil),
    ]
    for reply in replies {
        let back = try #require(AgentWire.decode(AgentWireReply.self, from: AgentWire.encode(reply)))
        #expect(back == reply)
    }
}

@Test func theEncodedLineEndsWithExactlyOneNewlineAndHasNoneInside() throws {
    let tricky = AgentWireReply(decision: "deny", message: "a\nb\r\nc\u{2028}d\u{0085}e\ttab \"quoted\" /slash/", answer: "x\ny")
    let lines: [Data] = [
        AgentWire.encode(sampleMessage),
        AgentWire.encode(tricky),
        AgentWire.encode(AgentWireMessage(hookEvent: "a\nb", payload: Data("x\ny\n".utf8), terminalBundleID: "c\nd", blocking: true, timeoutSeconds: 1, attended: true)),
    ]
    for line in lines {
        #expect(line.last == newlineOnTheEnd)
        #expect(line.filter { $0 == newlineOnTheEnd }.count == 1, "the only newline is the last byte")
        #expect(!line.contains(UInt8(ascii: "\r")))
    }
    #expect(AgentWire.decode(AgentWireReply.self, from: lines[1]) == tricky, "and the awkward text still comes back as it was")
}

@Test func decodeAcceptsALineWithOrWithoutItsNewline() throws {
    let line = AgentWire.encode(sampleMessage)
    #expect(AgentWire.decode(AgentWireMessage.self, from: line) == sampleMessage)
    #expect(AgentWire.decode(AgentWireMessage.self, from: line.dropLast()) == sampleMessage)
}

@Test func decodeGivesNilForGarbage() {
    let garbage: [Data] = [
        Data(), Data("\n".utf8), Data("not json\n".utf8), Data("{".utf8), Data("[]\n".utf8), Data("null\n".utf8), Data("42\n".utf8),
        Data("{}\n".utf8), Data([0xFF, 0xFE, 0x00, 0x01, 0x80, 0x0A]), Data(String(repeating: "[", count: 100_000).utf8),
        Data(#"{"hookEvent":"Stop"}"#.utf8),
        // Nested far deeper than a parser can follow on a worker thread's stack: refused, not a crash.
        Data(String(repeating: #"{"a":"#, count: 50_000).utf8), Data(String(repeating: #"{"decision":"#, count: 600).utf8),
        Data((String(repeating: #"{"a":"#, count: 600) + "1" + String(repeating: "}", count: 600)).utf8),
    ]
    for line in garbage {
        #expect(AgentWire.decode(AgentWireMessage.self, from: line) == nil)
        #expect(AgentWire.decode(AgentWireReply.self, from: line) == nil)
    }
}

/// Every way Foundation's JSON decoder will also read text that is not UTF-8.
private let nonUTF8Encodings: [String.Encoding] = [.utf16, .utf16LittleEndian, .utf16BigEndian, .utf32, .utf32LittleEndian, .utf32BigEndian]

@Test func decodeGivesNilForALineInUtf16OrUtf32() throws {
    // The decoder would read these, but the helper and Island only ever speak UTF-8, and a line with a NUL byte in it is
    // the sign of a document the depth guard cannot see into.
    let reply = #"{"decision":"allow"}"#
    let message = String(decoding: AgentWire.encode(sampleMessage).dropLast(), as: UTF8.self)
    for encoding in nonUTF8Encodings {
        let replyLine = try #require(reply.data(using: encoding))
        #expect(AgentWire.decode(AgentWireReply.self, from: replyLine) == nil, "a reply in \(encoding)")
        #expect(AgentWire.decode(AgentWireReply.self, from: replyLine + Data("\n".utf8)) == nil)
        let messageLine = try #require(message.data(using: encoding))
        #expect(AgentWire.decode(AgentWireMessage.self, from: messageLine) == nil, "a message in \(encoding)")
    }
    #expect(AgentWire.decode(AgentWireReply.self, from: Data(reply.utf8)) != nil, "the same reply in UTF-8 is fine")
    var withNul = Data(reply.utf8)
    withNul.insert(0x00, at: 5)
    #expect(AgentWire.decode(AgentWireReply.self, from: withNul) == nil)
}

@Test func aDeeplyNestedUtf16LineWithOneStrayQuoteLookalikeGivesNilAndNeverCrashes() throws {
    // U+2200 is the bytes 00 22 in UTF-16LE, which a guard reading UTF-8 takes for a quote and so stops counting brackets.
    let nested = #"{"decision":"allow","note":"\#u{2200}","deep":"# + String(repeating: #"{"a":"#, count: 5_000) + "1" + String(repeating: "}", count: 5_000) + "}"
    for encoding in nonUTF8Encodings {
        let line = try #require(nested.data(using: encoding))
        #expect(AgentWire.decode(AgentWireReply.self, from: line) == nil)
        #expect(AgentWire.decode(AgentWireMessage.self, from: line) == nil)
    }
}

@Test func decodeGivesNilForAValidLineOfTheWrongType() {
    // A reply read as a message, and a message read as a reply: each lacks the other's required fields.
    let reply = AgentWire.encode(AgentWireReply(decision: "allow", message: nil, answer: nil))
    #expect(AgentWire.decode(AgentWireMessage.self, from: reply) == nil)
    #expect(AgentWire.decode(AgentWireReply.self, from: AgentWire.encode(sampleMessage)) == nil)
    // Right keys, wrong value types.
    #expect(AgentWire.decode(AgentWireReply.self, from: Data(#"{"decision":7}"#.utf8)) == nil)
    #expect(AgentWire.decode(AgentWireMessage.self, from: Data(#"{"hookEvent":1,"payload":"AA==","blocking":"yes","timeoutSeconds":"x","attended":null}"#.utf8)) == nil)
}

@Test func decodeGivesNilForALineOverTheLimitAndAcceptsOneAtTheLimit() throws {
    func line(bundleIDLength: Int) -> Data {
        AgentWire.encode(AgentWireMessage(hookEvent: "Stop", payload: Data(), terminalBundleID: String(repeating: "a", count: bundleIDLength),
                                          blocking: false, timeoutSeconds: 0, attended: true))
    }
    // The limit counts the bytes of the line without its newline.
    let overhead = line(bundleIDLength: 0).count - 1
    let atLimit = line(bundleIDLength: AgentLimits.maxMessageBytes - overhead)
    #expect(atLimit.count - 1 == AgentLimits.maxMessageBytes)
    #expect(AgentWire.decode(AgentWireMessage.self, from: atLimit) != nil, "exactly the limit is still accepted")

    let over = line(bundleIDLength: AgentLimits.maxMessageBytes - overhead + 1)
    #expect(over.count - 1 == AgentLimits.maxMessageBytes + 1)
    #expect(AgentWire.decode(AgentWireMessage.self, from: over) == nil, "one byte over is refused although it is valid JSON")

    // A few megabytes: valid JSON, and plain garbage. Neither crashes.
    let huge = line(bundleIDLength: 5_000_000)
    #expect(AgentWire.decode(AgentWireMessage.self, from: huge) == nil)
    #expect(AgentWire.decode(AgentWireMessage.self, from: Data(repeating: 0x7B, count: 5_000_000)) == nil)
    #expect(AgentWire.decode(AgentWireReply.self, from: huge) == nil)
}

@Test func theWireLimitsAreTheOnesTheDesignFixed() {
    #expect(AgentLimits.maxMessageBytes == 1_048_576)
    #expect(AgentLimits.bannerSeconds == 30)
    #expect(AgentLimits.finishedBannerSeconds == 10)
    #expect(AgentLimits.requestLifetime == 600)
    #expect(AgentLimits.minimumTurnSeconds == 20)
    #expect(AgentLimits.hookTimeoutSeconds == 600)
}
