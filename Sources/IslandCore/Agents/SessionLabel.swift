import Foundation

/// The name an agent card shows for its session: the title Claude Code gave it, else its folder's name.
///
/// A session file (the hook's `transcript_path`) is one JSON object per line. Two kinds of line carry a title:
/// `{"type":"custom-title","customTitle":"…"}` (the person named it, with /rename or --name) and
/// `{"type":"ai-title","aiTitle":"…"}` (Claude Code made one up). Both are written again and again as the session goes on,
/// so the latest one is the one that counts, and only the end of the file is looked at, never the whole of it.
/// Nothing here throws: whatever goes wrong, the folder's name is the answer.
public enum SessionLabel {
    /// The longest label, in characters; the ellipsis of a cut one is counted inside it.
    public static let maxCharacters = 80
    /// What is shown when there is no title and not even a folder name to use.
    public static let fallbackName = "Claude Code"

    /// The label for a session. `tailBytes` is how much of the end of the file is read (a session file can be many megabytes).
    public static func read(transcriptPath: String?, cwd: String, tailBytes: Int = 512 * 1024) -> String {
        if let transcriptPath, !transcriptPath.isEmpty, let title = latestTitle(inFileAt: transcriptPath, tailBytes: tailBytes) {
            return title
        }
        return folderName(of: cwd)
    }

    // MARK: Reading the end of the file

    private static let newline = UInt8(ascii: "\n")
    /// Both kinds of title line hold this, so a line without it is not even parsed.
    private static let titleMarker = Data("-title".utf8)

    private enum Title {
        case custom(String)
        case ai(String)
    }

    private static func latestTitle(inFileAt path: String, tailBytes: Int) -> String? {
        // Only a regular file is opened: a folder holds no title, and opening a pipe could wait for ever.
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0, tailBytes > 0 else { return nil }
        let size = UInt64(info.st_size)
        let offset = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            // Asking for what was there a moment ago keeps the read short if the session is still writing to its file.
            guard let tail = try handle.read(upToCount: Int(size - offset)), !tail.isEmpty else { return nil }
            return latestTitle(inTail: [UInt8](tail), startsMidFile: offset > 0)
        } catch {
            return nil
        }
    }

    /// Goes through the lines from the last one backwards: the latest `custom-title` wins, and the latest `ai-title` is the
    /// answer when no `custom-title` is in the tail at all.
    private static func latestTitle(inTail bytes: [UInt8], startsMidFile: Bool) -> String? {
        var aiTitle: String?
        var lineEnd = bytes.count
        while true {
            let lineStart = bytes[..<lineEnd].lastIndex(of: newline).map { $0 + 1 } ?? 0
            // The first line of a tail that begins in the middle of the file is most likely cut in two, so it is not read.
            if lineStart == 0 && startsMidFile { break }
            if lineStart < lineEnd, let title = title(inLine: bytes[lineStart..<lineEnd]) {
                switch title {
                case .custom(let text): return text
                case .ai(let text): if aiTitle == nil { aiTitle = text }
                }
            }
            if lineStart == 0 { break }
            lineEnd = lineStart - 1
        }
        return aiTitle
    }

    /// The title a line carries, or nil when it is not a title line, does not parse, or its title is empty.
    private static func title(inLine line: ArraySlice<UInt8>) -> Title? {
        let data = Data(line)
        guard data.range(of: titleMarker) != nil,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        switch type {
        case "custom-title":
            return (object["customTitle"] as? String).flatMap(shortened).map(Title.custom)
        case "ai-title":
            return (object["aiTitle"] as? String).flatMap(shortened).map(Title.ai)
        default:
            return nil
        }
    }

    // MARK: Making it fit

    /// The folder the session runs in: its last path component, or the fallback when that is nothing.
    private static func folderName(of cwd: String) -> String {
        // An empty path would otherwise mean the folder Island itself runs in.
        guard !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fallbackName }
        return shortened(URL(fileURLWithPath: cwd).lastPathComponent) ?? fallbackName
    }

    /// One line of at most `maxCharacters` characters; nil when nothing visible is left of it.
    private static func shortened(_ text: String) -> String? {
        let line = singleLine(text)
        guard !line.isEmpty else { return nil }
        guard line.count > maxCharacters else { return line }
        // Cut on whole characters (an emoji, a letter with its accent), and leave no space in front of the ellipsis.
        var head = line.prefix(maxCharacters - 1)
        while head.last == " " { head = head.dropLast() }
        return String(head) + "…"
    }

    /// Every run of line breaks, tabs, other control characters and spaces becomes one space; the ends are trimmed.
    /// Everything else stays as it is, right-to-left text and emoji included.
    private static func singleLine(_ text: String) -> String {
        var result = ""
        var gap = false
        for character in text {
            if isGap(character) {
                gap = true
                continue
            }
            if gap && !result.isEmpty { result.append(" ") }
            gap = false
            result.append(character)
        }
        return result
    }

    private static func isGap(_ character: Character) -> Bool {
        character.isWhitespace || character.unicodeScalars.allSatisfy {
            switch $0.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: true
            default: false
            }
        }
    }
}
