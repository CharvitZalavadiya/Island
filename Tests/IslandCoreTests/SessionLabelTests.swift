import Foundation
import Testing
@testable import IslandCore

// The name an agent card shows: the session's own title, read from the end of its file, else its folder's name.
// Every file here is a synthetic one in the temporary folder; none of them is a real session.

private let megabyte = 1_048_576
private let folder = "/work/atlas"

// MARK: Making session files

/// One title entry as Claude Code writes it: `{"type":"custom-title","customTitle":"…","sessionId":"…"}`.
private func titleEntry(_ type: String, _ title: Any) -> String {
    let key = type == "custom-title" ? "customTitle" : "aiTitle"
    let object: [String: Any] = ["type": type, key: title, "sessionId": "5c0ffee5-0000-4000-8000-000000000001"]
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
}

private func custom(_ title: String) -> String { titleEntry("custom-title", title) }
private func auto(_ title: String) -> String { titleEntry("ai-title", title) }

/// A line that is neither title, nor short: what most of a session file is made of.
private func chatter(_ number: Int, padding: Int = 200) -> String {
    #"{"type":"assistant","message":{"role":"assistant","content":"line \#(number) "# + String(repeating: "x", count: padding) + #""}}"#
}

private func writeSession(_ lines: [String], in directory: URL, name: String = "session.jsonl") -> String {
    let url = directory.appendingPathComponent(name)
    try! (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    return url.path
}

/// A file of `size` bytes that holds only the given pieces; the rest is one hole that takes no room on disk and reads as zeros.
private func writeSparseSession(size: Int, pieces: [(offset: Int, text: String)], in directory: URL) -> String {
    let url = directory.appendingPathComponent("huge.jsonl")
    #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
    let handle = try! FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try! handle.truncate(atOffset: UInt64(size))
    for piece in pieces {
        try! handle.seek(toOffset: UInt64(piece.offset))
        try! handle.write(contentsOf: Data(piece.text.utf8))
    }
    return url.path
}

private func removing(_ directory: URL) { try? FileManager.default.removeItem(at: directory) }

// MARK: Which title wins

@Test func theLatestCustomTitleWinsOverAiTitle() {
    let directory = makeTempDirectory()
    defer { removing(directory) }
    // The person renamed the session twice; the automatic title kept being rewritten around the renames, also after the last one.
    let path = writeSession([
        auto("Auto title one"), chatter(1), custom("First name"), chatter(2), auto("Auto title two"),
        custom("Second name"), chatter(3), auto("Auto title three"), chatter(4),
    ], in: directory)
    #expect(SessionLabel.read(transcriptPath: path, cwd: folder) == "Second name")

    // A rename that came before a later automatic title still beats it: custom wins, then the latest of its own kind.
    let renamedFirst = writeSession([custom("My name"), chatter(1), auto("Automatic"), chatter(2)], in: directory, name: "b.jsonl")
    #expect(SessionLabel.read(transcriptPath: renamedFirst, cwd: folder) == "My name")
}

@Test func anAiTitleIsUsedWhenThereIsNoCustomTitle() {
    let directory = makeTempDirectory()
    defer { removing(directory) }
    let path = writeSession([chatter(1), auto("Early guess"), chatter(2), auto("Fix the login redirect"), chatter(3)], in: directory)
    #expect(SessionLabel.read(transcriptPath: path, cwd: folder) == "Fix the login redirect", "the latest automatic title, not the first")

    // Spaces after the colons and a different key order are still the same entry.
    let spaced = writeSession([#"{ "sessionId": "s", "aiTitle": "Spaced out", "type": "ai-title" }"#], in: directory, name: "spaced.jsonl")
    #expect(SessionLabel.read(transcriptPath: spaced, cwd: folder) == "Spaced out")
}

// MARK: When there is no title

@Test func theFolderNameIsUsedWhenThereIsNoTitleNoFileOrAnUnreadableFile() throws {
    let directory = makeTempDirectory()
    defer { removing(directory) }

    #expect(SessionLabel.read(transcriptPath: nil, cwd: folder) == "atlas", "the hook gave no file")
    #expect(SessionLabel.read(transcriptPath: "", cwd: folder) == "atlas", "an empty path is no file")
    #expect(SessionLabel.read(transcriptPath: directory.appendingPathComponent("missing.jsonl").path, cwd: folder) == "atlas")
    #expect(SessionLabel.read(transcriptPath: directory.path, cwd: folder) == "atlas", "a folder is not a session file")

    let untitled = writeSession([chatter(1), chatter(2), #"{"type":"user","message":{"content":"a title is not here"}}"#], in: directory)
    #expect(SessionLabel.read(transcriptPath: untitled, cwd: folder) == "atlas", "a session that has no title yet")

    // A message that only talks about a title (the entry is quoted inside a string) is not a title entry.
    let quoted = writeSession([#"{"type":"user","message":{"content":"{\"type\":\"custom-title\",\"customTitle\":\"Quoted\"}"}}"#], in: directory, name: "quoted.jsonl")
    #expect(SessionLabel.read(transcriptPath: quoted, cwd: folder) == "atlas")

    let empty = directory.appendingPathComponent("empty.jsonl")
    #expect(FileManager.default.createFile(atPath: empty.path, contents: Data()))
    #expect(SessionLabel.read(transcriptPath: empty.path, cwd: folder) == "atlas", "an empty file")

    let noise = directory.appendingPathComponent("noise.jsonl")
    try Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: noise)
    #expect(SessionLabel.read(transcriptPath: noise.path, cwd: folder) == "atlas", "bytes that are no text at all")

    // A file that may not be read (a person running as root can read anything, so there is nothing to check then).
    let locked = writeSession([auto("Locked away")], in: directory, name: "locked.jsonl")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
    if getuid() != 0 {
        #expect(SessionLabel.read(transcriptPath: locked, cwd: folder) == "atlas", "an unreadable file")
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked)

    // The folder's name is the last part of the path, whatever the path ends with, and never nothing.
    #expect(SessionLabel.read(transcriptPath: nil, cwd: "/Users/someone/projects/my app") == "my app")
    #expect(SessionLabel.read(transcriptPath: nil, cwd: "/work/atlas/") == "atlas")
    #expect(SessionLabel.read(transcriptPath: nil, cwd: "") == "Claude Code", "no folder either")
    #expect(SessionLabel.read(transcriptPath: nil, cwd: "  ") == "Claude Code")
}

@Test func aTitleThatIsEmptyOrBlankIsSkippedForTheOneBeforeIt() {
    let directory = makeTempDirectory()
    defer { removing(directory) }
    let path = writeSession([
        custom("Real name"), auto("Real guess"), chatter(1),
        custom(""), custom("   \n\t "), auto(""), auto("  "), chatter(2),
    ], in: directory)
    #expect(SessionLabel.read(transcriptPath: path, cwd: folder) == "Real name", "the blank renames are skipped, not shown")

    let onlyBlank = writeSession([custom(" "), auto("\n")], in: directory, name: "blank.jsonl")
    #expect(SessionLabel.read(transcriptPath: onlyBlank, cwd: folder) == "atlas")

    // A title that is not text (a number, nothing) is no title either.
    let notText = writeSession([auto("Kept"), titleEntry("ai-title", 42), titleEntry("custom-title", NSNull())], in: directory, name: "number.jsonl")
    #expect(SessionLabel.read(transcriptPath: notText, cwd: folder) == "Kept")
}

// MARK: Only the end of the file

@Test func onlyTheTailOfAHugeFileIsRead() throws {
    let directory = makeTempDirectory()
    defer { removing(directory) }
    let size = 50 * megabyte

    // The title sits about 60 KB from the end, with chatter on both sides (all of it inside the last 100 KB).
    let tailText = (1...150).map { chatter($0) }.joined(separator: "\n") + "\n" + custom("Found in the tail") + "\n"
        + (151...300).map { chatter($0) }.joined(separator: "\n") + "\n"
    let tail = (offset: size - tailText.utf8.count, text: tailText)
    #expect(tailText.utf8.count < 100 * 1024)

    let found = writeSparseSession(size: size, pieces: [(0, auto("Only at the start") + "\n"), tail], in: directory)
    let onDisk = try FileManager.default.attributesOfItem(atPath: found)[.size] as? Int
    #expect(onDisk == size, "the file really is 50 MB long")

    var label = ""
    let spent = ContinuousClock().measure { label = SessionLabel.read(transcriptPath: found, cwd: folder) }
    #expect(label == "Found in the tail")
    #expect(spent < .seconds(1), "the tail is read, not the whole file")

    // A title that is only in the first 40 MB is out of reach, so the folder's name is what is left.
    let early = writeSparseSession(size: size, pieces: [
        (0, custom("First line of the file") + "\n"),
        (20 * megabyte, "\n" + custom("Twenty megabytes in") + "\n"),
        (40 * megabyte - 4096, "\n" + auto("Just under forty megabytes") + "\n"),
        (size - 2048, "\n" + chatter(1) + "\n"),
    ], in: directory)
    #expect(SessionLabel.read(transcriptPath: early, cwd: folder) == "atlas")

    // The size of the window is the caller's to choose: a title just beyond a small window is not seen, one inside it is.
    let small = writeSession([custom("Far back")] + (1...40).map { chatter($0) } + [auto("Near the end")] + (41...45).map { chatter($0) }, in: directory, name: "small.jsonl")
    #expect(SessionLabel.read(transcriptPath: small, cwd: folder) == "Far back", "the default window holds the whole small file")
    #expect(SessionLabel.read(transcriptPath: small, cwd: folder, tailBytes: 4096) == "Near the end")
    #expect(SessionLabel.read(transcriptPath: small, cwd: folder, tailBytes: 600) == "atlas", "neither title is inside 600 bytes")
    #expect(SessionLabel.read(transcriptPath: small, cwd: folder, tailBytes: 0) == "atlas")
    #expect(SessionLabel.read(transcriptPath: small, cwd: folder, tailBytes: -5) == "atlas")
}

@Test func aTruncatedFirstLineInTheTailAndGarbageLinesAreSkipped() throws {
    let directory = makeTempDirectory()
    defer { removing(directory) }

    // The window starts in the middle of the first title line: what is left of it must not be taken for a title,
    // and the damaged and junk lines after it must not stop the scan at the complete line.
    let first = custom("Cut in half") + "\n"
    let rest = [
        chatter(1),
        auto("Whole title"),
        #"{"type":"custom-title","customTitle":"Never finished"#,
        "this is not json at all, but it says custom-title",
        #"{"type":"ai-title","aiTitle":}"#,
        "[1, 2, 3]",
        "",
        "\u{1}\u{2}\u{3} ai-title",
        chatter(2),
    ].joined(separator: "\n") + "\n"
    let path = directory.appendingPathComponent("cut.jsonl")
    try (first + rest).write(to: path, atomically: true, encoding: .utf8)
    let window = rest.utf8.count + 12      // 12 bytes into the title line from its end: the cut is inside it
    #expect(SessionLabel.read(transcriptPath: path.path, cwd: folder, tailBytes: window) == "Whole title")

    // Where nothing complete is left in the window, the cut line gives nothing and the folder's name is used.
    let onlyCut = directory.appendingPathComponent("only-cut.jsonl")
    try (custom("Cut in half") + "\n" + chatter(1) + "\n").write(to: onlyCut, atomically: true, encoding: .utf8)
    #expect(SessionLabel.read(transcriptPath: onlyCut.path, cwd: folder, tailBytes: chatter(1).utf8.count + 30) == "atlas")

    // The whole file, with no cut at all: a title on the very first line counts, so it is only a cut line that is dropped.
    let wholeFile = writeSession([custom("On the first line"), chatter(1)], in: directory, name: "first-line.jsonl")
    #expect(SessionLabel.read(transcriptPath: wholeFile, cwd: folder) == "On the first line")

    // A file whose last line has no newline after it, and a CRLF file.
    let noNewline = directory.appendingPathComponent("no-newline.jsonl")
    try (chatter(1) + "\n" + auto("Last line, no newline")).write(to: noNewline, atomically: true, encoding: .utf8)
    #expect(SessionLabel.read(transcriptPath: noNewline.path, cwd: folder) == "Last line, no newline")
    let crlf = directory.appendingPathComponent("crlf.jsonl")
    try ([chatter(1), custom("Windows line ends"), chatter(2)].joined(separator: "\r\n") + "\r\n").write(to: crlf, atomically: true, encoding: .utf8)
    #expect(SessionLabel.read(transcriptPath: crlf.path, cwd: folder) == "Windows line ends")
}

// MARK: One short line

@Test func theLabelIsSingleLineAndCappedAt80Characters() {
    let directory = makeTempDirectory()
    defer { removing(directory) }
    var number = 0
    func label(_ title: String, cwd: String = folder) -> String {
        number += 1
        return SessionLabel.read(transcriptPath: writeSession([auto(title)], in: directory, name: "\(number).jsonl"), cwd: cwd)
    }

    // Line breaks, tabs and other control characters become single spaces; the ends are trimmed.
    #expect(label("Fix the login\nbug\r\nnow\tplease\u{07}ok") == "Fix the login bug now please ok")
    #expect(label("\n\n  padded  \t\n") == "padded")
    #expect(label("two\n\n\n\nparagraphs") == "two paragraphs")
    #expect(label("line\u{2028}separator\u{2029}here") == "line separator here")
    #expect(label("nul\u{0}inside\u{7F}and delete") == "nul inside and delete")

    // 500 characters: 79 of them and the ellipsis, 80 in all.
    let long = String(repeating: "abcdefghij", count: 50)
    #expect(label(long) == String(long.prefix(79)) + "…")
    #expect(label(long).count == 80)
    let exactly80 = String(repeating: "y", count: 80)
    #expect(label(exactly80) == exactly80, "80 characters fit as they are")
    #expect(label(exactly80 + "y") == String(repeating: "y", count: 79) + "…", "81 do not")
    #expect(label(String(repeating: "word\n", count: 100)) == String(repeating: "word ", count: 15) + "word…", "a long title with line breaks inside is one capped line")
    let spaceAtTheCut = String(repeating: "z", count: 78) + " " + String(repeating: "z", count: 30)
    #expect(label(spaceAtTheCut) == String(repeating: "z", count: 78) + "…", "no space is left in front of the ellipsis")

    // Right-to-left text is kept as it is, and cut like any other, on a letter and never in the middle of one.
    let hebrew = "תיקון באג בהתחברות"
    #expect(label(hebrew) == hebrew)
    #expect(label("Fix באג login ‏שלום") == "Fix באג login ‏שלום", "mixed directions, with a right-to-left mark")
    let arabic = String(repeating: "مرحبا بالعالم ", count: 40)
    let arabicLabel = label(arabic)
    #expect(arabicLabel.count <= 80 && arabicLabel.hasSuffix("…"))
    #expect(arabic.hasPrefix(arabicLabel.dropLast().trimmingCharacters(in: .whitespaces)))

    // Emoji are whole: a family, a flag and a letter with an accent each count as one character and are never split.
    let family = "👨‍👩‍👧‍👦"
    let familyLabel = label(String(repeating: family, count: 100))
    #expect(familyLabel == String(repeating: family, count: 79) + "…")
    #expect(familyLabel.count == 80)
    #expect(label("🇮🇳 India 🎉 ée\u{301}") == "🇮🇳 India 🎉 ée\u{301}")
    let flags = label(String(repeating: "🇮🇳", count: 90))
    #expect(flags == String(repeating: "🇮🇳", count: 79) + "…")

    // The folder's name gets the same care.
    #expect(label("", cwd: "/work/at\nlas\tapp") == "at las app")
    #expect(label("", cwd: "/work/" + String(repeating: "q", count: 200)) == String(repeating: "q", count: 79) + "…")
    #expect(label("", cwd: "/work/\n\t") == "Claude Code", "a name made of nothing visible")
    #expect(label("", cwd: "/work/مشروع") == "مشروع")
}
