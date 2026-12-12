import Foundation

/// One line of a song's lyrics, and when it starts being sung (0 for lyrics that are not timed).
public struct LyricLine: Equatable, Sendable {
    public var time: TimeInterval
    public var text: String

    public init(time: TimeInterval, text: String) {
        self.time = time
        self.text = text
    }
}

/// A song's lyrics: timed (each line says when it is sung, so the current one can be followed) or plain text.
public struct Lyrics: Equatable, Sendable {
    public var lines: [LyricLine]
    public var isSynced: Bool

    public init(lines: [LyricLine], isSynced: Bool) {
        self.lines = lines
        self.isSynced = isSynced
    }

    /// The line being sung at `time` (seconds into the song): the last one that has started. Nil before the first line, and always
    /// nil for lyrics that are not timed.
    public func currentIndex(at time: TimeInterval) -> Int? {
        guard isSynced, !lines.isEmpty, time >= lines[0].time else { return nil }
        var low = 0, high = lines.count - 1
        while low < high {                      // the last line whose time is not after `time`
            let middle = (low + high + 1) / 2
            if lines[middle].time <= time { low = middle } else { high = middle - 1 }
        }
        return low
    }

    public var isEmpty: Bool { lines.allSatisfy { $0.text.isEmpty } }
}

/// Reads the LRC format that synced lyrics come in: lines like `[01:23.45] words`, several stamps allowed on one line
/// (`[00:10.00][01:30.00] chorus`), and tags such as `[ar:Artist]` that are not lyrics.
public enum LRC {
    /// The timed lines, in the order they are sung. A line with no words is kept (it is a pause) and shown as an empty line.
    public static func parse(_ text: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
            var times: [TimeInterval] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let inside = rest[rest.index(after: rest.startIndex)..<close]
                guard let time = stamp(inside) else { break }
                times.append(time)
                rest = rest[rest.index(after: close)...]
            }
            guard !times.isEmpty else { continue }              // a tag, or a line with no stamp
            let words = rest.trimmingCharacters(in: .whitespaces)
            for time in times { lines.append(LyricLine(time: time, text: words)) }
        }
        // Stable: lines with the same stamp keep their order.
        return lines.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }

    /// Plain lyrics, one entry per line (blank lines kept, none at the very start or end).
    public static func plain(_ text: String) -> [LyricLine] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { LyricLine(time: 0, text: $0.trimmingCharacters(in: .whitespaces)) }
        while lines.first?.text.isEmpty == true { lines.removeFirst() }
        while lines.last?.text.isEmpty == true { lines.removeLast() }
        return lines
    }

    /// `mm:ss`, `mm:ss.xx` or `mm:ss.xxx` (also with a colon before the fraction); nil for anything else, such as `ar:Artist`.
    private static func stamp(_ text: Substring) -> TimeInterval? {
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0, parts[0].allSatisfy(\.isNumber) else { return nil }
        let rest = parts[1].replacingOccurrences(of: ":", with: ".")
        guard rest.allSatisfy({ $0.isNumber || $0 == "." }), let seconds = Double(rest), seconds >= 0, seconds < 60 else { return nil }
        return TimeInterval(minutes) * 60 + seconds
    }
}

/// What a lyrics service said about a song.
public enum LyricsLookup: Equatable, Sendable {
    case found(Lyrics)
    /// The song has no words.
    case instrumental
    case notFound
}

/// The lyrics service Island asks, once the person has switched lyrics on: LRCLIB, a free public service with timed lyrics. What it is
/// told is the song's title, artist, album and length, and nothing else (no account, no token).
public enum LyricsRequests {
    public static let base = URL(string: "https://lrclib.net")!

    public static func get(title: String, artist: String, album: String?, duration: TimeInterval?) -> URLRequest {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = "/api/get"
        var items = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        if let album, !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        if let duration, duration > 0 { items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        components.queryItems = items
        // URLComponents leaves "+" as it is, and a server reads that as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!, timeoutInterval: 10)
        request.setValue("Island (macOS menu bar app)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}

public enum LyricsDecoding {
    private struct Wire: Decodable {
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?
    }

    /// The answer for a song that was found. Timed lyrics are preferred; plain ones are kept when that is all there is.
    public static func lookup(from data: Data) throws -> LyricsLookup {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw LyricsError.unreadable }
        if wire.instrumental == true { return .instrumental }
        if let synced = wire.syncedLyrics {
            let lines = LRC.parse(synced)
            let lyrics = Lyrics(lines: lines, isSynced: true)
            if !lyrics.isEmpty { return .found(lyrics) }
        }
        if let plain = wire.plainLyrics {
            let lyrics = Lyrics(lines: LRC.plain(plain), isSynced: false)
            if !lyrics.isEmpty { return .found(lyrics) }
        }
        return .notFound
    }
}

public enum LyricsError: Error, Equatable, Sendable {
    case unreadable
    /// The service could not be reached or answered with an error.
    case unavailable
}
