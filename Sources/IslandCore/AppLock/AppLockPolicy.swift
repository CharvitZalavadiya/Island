import Foundation

/// How soon an app that was opened with the password asks again once the person has left it.
public enum AppLockRelock: String, CaseIterable, Sendable {
    case everyTime, oneMinute, fiveMinutes, fifteenMinutes, whenAppQuits

    public var title: String {
        switch self {
        case .everyTime: "Every time"
        case .oneMinute: "After 1 minute away"
        case .fiveMinutes: "After 5 minutes away"
        case .fifteenMinutes: "After 15 minutes away"
        case .whenAppQuits: "Only after the app quits"
        }
    }

    /// How long the person may be away before it asks again; nil when time never makes it ask again.
    public var seconds: TimeInterval? {
        switch self {
        case .everyTime: 0
        case .oneMinute: 60
        case .fiveMinutes: 300
        case .fifteenMinutes: 900
        case .whenAppQuits: nil
        }
    }
}

/// Which apps App lock will not take: the ones Island or the Mac itself cannot work without, and Island.
public enum AppLockRules {
    /// Finder is behind every desktop click, so locking it would put the lock in the way of the whole Mac.
    public static let neverLocked: Set<String> = [
        "com.apple.finder", "com.apple.loginwindow", "com.apple.dock", "com.apple.systemuiserver", "com.apple.SecurityAgent",
    ]

    public static func canLock(_ bundleIdentifier: String, island: String?) -> Bool {
        !bundleIdentifier.isEmpty && bundleIdentifier != island && !neverLocked.contains(bundleIdentifier)
    }
}

/// How long the person may be away from one locked thing (an app or a website) before it asks again. Each entry has its own.
/// Kept as plain seconds in the settings: 0 asks every time, -1 asks again only when the app quits (or Island does, for a website).
public struct AppLockDelay: Equatable, Hashable, Sendable {
    /// What is saved: seconds, 0 for every time, -1 for "never because of time".
    public let stored: Int

    public static let everyTime = AppLockDelay(stored: 0)
    public static let untilQuit = AppLockDelay(stored: -1)
    /// What a newly locked app or website gets: one minute.
    public static let standard = AppLockDelay.minutes(1)
    public static let longestMinutes = 24 * 60

    /// Anything unreadable asks every time: the safe way round. More than a day is a day.
    public init(stored: Int) {
        switch stored {
        case -1: self.stored = -1
        case ..<1: self.stored = 0
        default: self.stored = min(stored, Self.longestMinutes * 60)
        }
    }

    public static func minutes(_ count: Int) -> AppLockDelay { AppLockDelay(stored: min(max(count, 1), longestMinutes) * 60) }

    /// What the older, one-for-all setting said.
    public init(_ relock: AppLockRelock) {
        switch relock.seconds {
        case nil: self = .untilQuit
        case let seconds?: self.init(stored: Int(seconds))
        }
    }

    /// How long the person may be away before it asks again; nil when time never makes it ask again.
    public var seconds: TimeInterval? { stored < 0 ? nil : TimeInterval(stored) }

    /// The whole minutes of a timed delay (nil for "every time" and "until quit").
    public var wholeMinutes: Int? { stored >= 60 ? stored / 60 : nil }

    /// "After 5 minutes away", for a menu. `site` words the last choice for a website.
    public func title(site: Bool = false) -> String {
        if stored == 0 { return "Every time" }
        if stored < 0 { return site ? "Until Island quits" : "Only after the app quits" }
        let minutes = stored / 60
        if stored % 3600 == 0 { let hours = stored / 3600; return "After \(hours) hour\(hours == 1 ? "" : "s") away" }
        if stored % 60 == 0 { return "After \(minutes) minute\(minutes == 1 ? "" : "s") away" }
        return "After \(stored) seconds away"
    }

    /// A shorter form for a small button: "1 min", "2 hours", "Every time".
    public var shortTitle: String {
        if stored == 0 { return "Every time" }
        if stored < 0 { return "Until quit" }
        if stored % 3600 == 0 { let hours = stored / 3600; return "\(hours) hour\(hours == 1 ? "" : "s")" }
        if stored % 60 == 0 { return "\(stored / 60) min" }
        return "\(stored) sec"
    }

    /// The choices a menu offers (the person can also type their own number of minutes).
    public static let presets: [AppLockDelay] = [.everyTime, .minutes(1), .minutes(5), .minutes(15), .minutes(30), .minutes(60), .untilQuit]
}

/// Which locked things the person has opened, and so which must ask for the password when they come to the front. `Key` names
/// the thing: a process for an app, the entry for a website. Nothing here outlives Island: it is all in memory, so quitting Island
/// forgets it, and with nothing running nothing asks. Each question brings the thing's own delay.
public struct AppLockSessions<Key: Hashable & Sendable>: Sendable {
    private var sessions: [Key: Session] = [:]

    private enum Session: Sendable {
        case inUse
        case away(since: Date)
    }

    public init() {}

    /// The thing came to the front. Returns whether it must ask for the password; if not, it is in use again.
    public mutating func comesToFront(_ key: Key, delay: AppLockDelay, now: Date) -> Bool {
        guard let session = sessions[key] else { return true }
        switch session {
        case .inUse:
            return false
        case .away(let since):
            guard let seconds = delay.seconds else {
                sessions[key] = .inUse
                return false
            }
            // A clock that went backwards counts as time that has passed: when unsure it asks.
            if now >= since, now.timeIntervalSince(since) < seconds {
                sessions[key] = .inUse
                return false
            }
            sessions[key] = nil
            return true
        }
    }

    /// Whether it would open without asking at this moment, without changing anything (what a view asks while it draws).
    public func isOpen(_ key: Key, delay: AppLockDelay, now: Date) -> Bool {
        guard let session = sessions[key] else { return false }
        switch session {
        case .inUse: return true
        case .away(let since):
            guard let seconds = delay.seconds else { return true }
            return now >= since && now.timeIntervalSince(since) < seconds
        }
    }

    /// The person opened it with the password (or Touch ID).
    public mutating func opened(_ key: Key) { sessions[key] = .inUse }

    /// It is no longer in front (the person went elsewhere).
    public mutating func leftFront(_ key: Key, at date: Date) {
        if case .inUse? = sessions[key] { sessions[key] = .away(since: date) }
    }

    /// It is gone (the app quit): the next one asks.
    public mutating func closed(_ key: Key) { sessions[key] = nil }

    /// Everything asks again: the Mac went to sleep or was locked, or the lock was changed.
    public mutating func forgetAll() { sessions = [:] }
}

/// The apps' side of `AppLockSessions`, by process. `relock` is the delay for an app that has none of its own.
public struct AppLockPolicy: Sendable {
    public var relock: AppLockRelock
    private var sessions = AppLockSessions<Int32>()

    public init(relock: AppLockRelock = .everyTime) { self.relock = relock }

    /// A locked app came to the front. Returns whether it must ask for the password; if not, it is in use again.
    public mutating func comesToFront(pid: Int32, now: Date) -> Bool { comesToFront(pid: pid, delay: AppLockDelay(relock), now: now) }

    public mutating func comesToFront(pid: Int32, delay: AppLockDelay, now: Date) -> Bool {
        sessions.comesToFront(pid, delay: delay, now: now)
    }

    /// The person opened the app with the password (or Touch ID).
    public mutating func opened(pid: Int32) { sessions.opened(pid) }

    /// The app is no longer in front (the person went to another app).
    public mutating func leftFront(pid: Int32, at date: Date) { sessions.leftFront(pid, at: date) }

    public mutating func quit(pid: Int32) { sessions.closed(pid) }

    /// Every app asks again: the Mac went to sleep or was locked, or the lock was changed.
    public mutating func forgetAll() { sessions.forgetAll() }
}

/// Wrong tries at the password: after a few, it makes the person wait a little before the next one, longer each time.
public struct AppLockAttempts: Sendable {
    public static let freeTries = 5
    private(set) var failures = 0
    private(set) var pausedUntil = Date.distantPast

    public init() {}

    /// How many seconds before the next try is allowed (0 when one is allowed now).
    public func wait(now: Date) -> TimeInterval { max(0, pausedUntil.timeIntervalSince(now)) }

    public mutating func failed(now: Date) {
        failures += 1
        guard failures >= Self.freeTries else { return }
        let steps = min(failures - Self.freeTries, 4)               // 5, 10, 20, 40, 80 seconds
        pausedUntil = now.addingTimeInterval(5 * pow(2, Double(steps)))
    }

    public mutating func succeeded() {
        failures = 0
        pausedUntil = .distantPast
    }
}
