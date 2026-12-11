import Foundation

/// Which websites App lock guards. A site is locked by its host name ("web.whatsapp.com"); it covers that host and every host under
/// it ("whatsapp.com" covers "web.whatsapp.com" too), and "www." does not count as part of the name.
public enum AppLockSites {
    /// The host name for what the person typed: a bare name, or a whole address (the path and the rest are dropped). Nil when it is
    /// not something that can be a website (no dot, spaces, odd characters).
    public static func host(from text: String) -> String? {
        var typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !typed.contains(" ") else { return nil }
        if !typed.contains("://") { typed = "https://" + typed }
        guard let host = URL(string: typed)?.host else { return nil }
        return clean(host)
    }

    /// The lowercase host without "www." and any trailing dot; nil if it is not a plausible host name.
    private static func clean(_ raw: String) -> String? {
        var host = raw.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        guard !host.isEmpty, host.count <= 253 else { return nil }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-.")
        guard host.allSatisfy({ allowed.contains($0) }) else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasSuffix("-") }) else { return nil }
        guard labels.count >= 2 || host == "localhost" else { return nil }
        return host
    }

    /// The entry that guards the page at `url`: the most specific one that matches its host. Nil for a page that is not on a locked site
    /// (and for anything but web addresses).
    public static func entry(for url: URL?, in entries: [String]) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host.flatMap(clean)
        else { return nil }
        return entries.filter { host == $0 || host.hasSuffix("." + $0) }.max { $0.count < $1.count }
    }
}
