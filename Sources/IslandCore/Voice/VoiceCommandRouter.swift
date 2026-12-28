import Foundation

/// What a spoken request turns into.
public enum VoiceCommand: Equatable, Sendable {
    /// "open youtube": try an installed app called `name`; if none, open `site` (nil: the router does not know a site).
    case open(name: String, site: URL?)
    /// "search youtube for lo-fi beats": `site` is the spoken site name ("youtube"), `url` the results page.
    case search(site: String, query: String, url: URL)
    /// Everything else, carried as the transcript trimmed and otherwise unchanged.
    case askClaude(text: String)
}

/// Decides which spoken requests are simple enough to run at once and sends every other one to Claude.
///
/// Claude can do anything a short command can, only slower, so the rule is: when in doubt, ask Claude. A request is a quick
/// command only when it is plainly one ("open safari", "search youtube for lo-fi"); the check is deliberately narrow so a long
/// chain that merely starts with "open" ("open iterm and create a new claude session then check jira") is never taken as just
/// "open iTerm". The spoken text is untrusted: it is only ever compared, split and percent-encoded here, never joined into a
/// shell or AppleScript string.
public enum VoiceCommandRouter {
    public static func route(_ transcript: String) -> VoiceCommand {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = VoiceCommand.askClaude(text: text)

        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        stripTrailingNoise(&words)
        stripLeadingPoliteWords(&words)
        guard let verb = words.first?.lowercased() else { return fallback }
        let rest = Array(words.dropFirst())

        if verb == "search" { return search(rest) ?? fallback }
        if openVerbs.contains(verb) { return open(rest) ?? fallback }
        return fallback
    }

    // MARK: - Cleaning the spoken words

    private static let openVerbs: Set<String> = ["open", "launch", "start"]
    /// Polite and wake words that may come before the request, as lowercase word runs.
    private static let politePrefixes: [[String]] = [["please"], ["hey", "island"], ["can", "you"], ["could", "you"]]
    /// Words that join one request to the next: their presence means more than one step.
    private static let chainWords: Set<String> = ["and", "then"]

    /// Drops the sentence punctuation a recognizer adds at the end, and a closing "please".
    private static func stripTrailingNoise(_ words: inout [String]) {
        func stripPunctuation() {
            while var last = words.last {
                while let c = last.last, ".?!".contains(c) { last.removeLast() }
                if last.isEmpty { words.removeLast() } else { words[words.count - 1] = last; return }
            }
        }
        stripPunctuation()
        if words.count > 1, words.last?.lowercased() == "please" {
            words.removeLast()
            stripPunctuation()
        }
    }

    private static func stripLeadingPoliteWords(_ words: inout [String]) {
        func lowered(_ word: String) -> String {
            var w = word.lowercased()
            while let c = w.last, c == "," { w.removeLast() }
            return w
        }
        var stripped = true
        while stripped {
            stripped = false
            for prefix in politePrefixes where words.count >= prefix.count && zip(words, prefix).allSatisfy({ lowered($0) == $1 }) {
                words.removeFirst(prefix.count)
                stripped = true
                break
            }
        }
    }

    /// True when the words hold a comma, "and" or "then": a chain of steps, not one command.
    private static func isChain(_ words: [String]) -> Bool {
        words.contains { $0.contains(",") || chainWords.contains($0.lowercased()) }
    }

    // MARK: - Open

    /// Sites the router can open by name when no app of that name is installed.
    private static let knownSites: [String: URL] = [
        "youtube": URL(string: "https://www.youtube.com")!,
        "google": URL(string: "https://www.google.com")!,
        "gmail": URL(string: "https://mail.google.com")!,
        "github": URL(string: "https://github.com")!,
        "google calendar": URL(string: "https://calendar.google.com")!,
        "google drive": URL(string: "https://drive.google.com")!,
        "google maps": URL(string: "https://maps.google.com")!,
        "linkedin": URL(string: "https://www.linkedin.com")!,
        "netflix": URL(string: "https://www.netflix.com")!,
        "wikipedia": URL(string: "https://www.wikipedia.org")!,
    ]

    /// "open safari": one to three words after the verb and no chain word. Longer or chained requests are several steps. A file
    /// name ("open readme.md", "open report dot pdf") is not an app or a page: Claude takes it.
    private static func open(_ rest: [String]) -> VoiceCommand? {
        guard (1...3).contains(rest.count), !isChain(rest), !namesAFile(rest) else { return nil }
        let name = rest.joined(separator: " ")
        if let site = knownSites[name.lowercased()] { return .open(name: name, site: site) }
        return .open(name: name, site: spokenAddress(rest))
    }

    /// "github dot com" or "example.org" as an https address; nil unless it reads as `label(.label)+` with a top-level part of
    /// two or more letters. Spaces are dropped, but the top-level part has to be the last spoken word (or follow "dot" or a
    /// dot), so "github.com slash" is not read as the address "github.comslash".
    private static func spokenAddress(_ words: [String]) -> URL? {
        let tokens = words.map { $0.lowercased() }
        let joined = tokens.map { $0 == "dot" ? "." : $0 }.joined()
        let parts = joined.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let tld = parts.last, parts.allSatisfy(isLabel),
              tld.count >= 2, tld.allSatisfy({ $0.isASCII && $0.isLetter }),
              let last = tokens.last else { return nil }
        if last == tld {
            guard tokens.count > 1, tokens[tokens.count - 2] == "dot" || tokens[tokens.count - 2].hasSuffix(".") else { return nil }
        } else if !last.hasSuffix("." + tld) {
            return nil
        }
        return URL(string: "https://" + joined)
    }

    /// Endings of file names. Something spoken that ends in one of these after a dot (or the word "dot") is a file, never made
    /// into a web address. Several are also real top-level domains (.md, .py, .sh, .app, .zip, .mov): by voice a file is far more
    /// likely, and a site there can still be reached through Claude. Endings that are mostly sites (.com, .org, .io, .dev, .ai,
    /// .rs for docs.rs, ...) are deliberately not here.
    static let fileExtensions: Set<String> = [
        "pdf", "txt", "rtf", "md", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "tsv", "json", "xml", "yaml", "yml", "toml",
        "log", "sql", "py", "js", "ts", "tsx", "jsx", "swift", "sh", "zsh", "rb", "java", "kt", "cpp", "html", "htm", "css",
        "png", "jpg", "jpeg", "gif", "svg", "heic", "webp", "mov", "mp4", "mp3", "wav", "app", "dmg", "pkg", "zip", "tar", "gz",
        "rar", "plist",
    ]

    /// True when the words, read as one name ("dot" as "."), end in a dot and a file ending: "readme.md", "report dot pdf".
    private static func namesAFile(_ words: [String]) -> Bool {
        let joined = words.map { $0.lowercased() == "dot" ? "." : $0.lowercased() }.joined()
        guard let dot = joined.lastIndex(of: "."), dot != joined.startIndex else { return false }
        return fileExtensions.contains(String(joined[joined.index(after: dot)...]))
    }

    /// A host label: ASCII letters, digits and inner hyphens.
    private static func isLabel(_ label: String) -> Bool {
        guard let first = label.first, let last = label.last else { return false }
        func alnum(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }
        return alnum(first) && alnum(last) && label.allSatisfy { alnum($0) || $0 == "-" }
    }

    // MARK: - Search

    private struct SearchSite {
        /// The spoken name, lowercase, as words.
        let name: [String]
        let host: String
        let path: String
        /// Query items that come before the search words, already safe to put in a URL.
        let fixedQuery: String
        let queryName: String
    }

    private static let searchSites: [SearchSite] = [
        SearchSite(name: ["youtube"], host: "www.youtube.com", path: "/results", fixedQuery: "", queryName: "search_query"),
        SearchSite(name: ["google"], host: "www.google.com", path: "/search", fixedQuery: "", queryName: "q"),
        SearchSite(name: ["github"], host: "github.com", path: "/search", fixedQuery: "", queryName: "q"),
        SearchSite(name: ["wikipedia"], host: "en.wikipedia.org", path: "/w/index.php", fixedQuery: "", queryName: "search"),
        SearchSite(name: ["google", "maps"], host: "www.google.com", path: "/maps/search/", fixedQuery: "api=1&", queryName: "query"),
    ]

    /// A search that is longer than this is more than "look this up"; Claude takes it.
    private static let longestQuery = 10

    /// "search youtube for lo-fi beats" and "search for lo-fi beats on youtube", only for sites with a template.
    private static func search(_ rest: [String]) -> VoiceCommand? {
        let lower = rest.map { $0.lowercased() }
        for site in searchSites {
            let n = site.name.count
            // search <site> for <query>
            if lower.count > n + 1, Array(lower[..<n]) == site.name, lower[n] == "for",
               let command = makeSearch(site, query: Array(rest[(n + 1)...])) {
                return command
            }
            // search for <query> on|in <site>
            let preposition = lower.count - n - 1
            if preposition >= 2, lower.first == "for", ["on", "in"].contains(lower[preposition]),
               Array(lower[(preposition + 1)...]) == site.name,
               let command = makeSearch(site, query: Array(rest[1..<preposition])) {
                return command
            }
        }
        return nil
    }

    private static func makeSearch(_ site: SearchSite, query words: [String]) -> VoiceCommand? {
        guard !words.isEmpty, words.count <= longestQuery, !isChain(words) else { return nil }
        let query = words.joined(separator: " ")
        var components = URLComponents()
        components.scheme = "https"
        components.host = site.host
        components.path = site.path
        // Everything but unreserved characters is escaped, so "&", "#", "%", "?", "+", quotes and non-ASCII text stay one value.
        components.percentEncodedQuery = site.fixedQuery + site.queryName + "=" + percentEncoded(query)
        guard let url = components.url else { return nil }
        return .search(site: site.name.joined(separator: " "), query: query, url: url)
    }

    private static let unreservedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func percentEncoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? ""
    }
}
