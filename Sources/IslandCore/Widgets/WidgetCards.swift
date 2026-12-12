import Foundation

/// The cards the widget board can show.
public enum WidgetCardKind: String, CaseIterable, Sendable {
    case nowPlaying, keepAwake, focusTimer, nextEvent, tasks, systemStats

    public var title: String {
        switch self {
        case .nowPlaying: "Now playing"
        case .keepAwake: "Keep awake"
        case .nextEvent: "Next event"
        case .focusTimer: "Focus timer"
        case .tasks: "Tasks"
        case .systemStats: "System"
        }
    }

    public var symbol: String {
        switch self {
        case .nowPlaying: "music.note"
        case .keepAwake: "cup.and.saucer.fill"
        case .nextEvent: "calendar"
        case .focusTimer: "timer"
        case .tasks: "checklist"
        case .systemStats: "cpu"
        }
    }

    /// A line for the settings.
    public var summary: String {
        switch self {
        case .nowPlaying: "What is playing, with previous, play and next, and a lyrics button when the song has lyrics."
        case .keepAwake: "Shows while the Mac is being kept awake, with the time left and a button to stop it."
        case .nextEvent: "Your next calendar event and when it starts."
        case .focusTimer: "The Focus timer while it runs."
        case .tasks: "How many tasks are left in your list."
        case .systemStats: "Processor and memory use."
        }
    }

    /// Whether the card can show something private: what its details say is hidden on the lock screen unless the person allows it.
    public var hasPrivateDetails: Bool { self == .nextEvent || self == .tasks }
}

/// Where the board sits on the screen: one of the nine places of a three by three grid.
public enum WidgetPosition: String, CaseIterable, Sendable {
    case topLeft, topCenter, topRight
    case centerLeft, center, centerRight
    case bottomLeft, bottomCenter, bottomRight

    /// 0 for the top row, 1 for the middle, 2 for the bottom.
    public var row: Int {
        switch self {
        case .topLeft, .topCenter, .topRight: 0
        case .centerLeft, .center, .centerRight: 1
        case .bottomLeft, .bottomCenter, .bottomRight: 2
        }
    }

    /// 0 for the left column, 1 for the middle, 2 for the right.
    public var column: Int {
        switch self {
        case .topLeft, .centerLeft, .bottomLeft: 0
        case .topCenter, .center, .bottomCenter: 1
        case .topRight, .centerRight, .bottomRight: 2
        }
    }

    public var title: String {
        switch self {
        case .topLeft: "Top left"
        case .topCenter: "Top center"
        case .topRight: "Top right"
        case .centerLeft: "Middle left"
        case .center: "Center"
        case .centerRight: "Middle right"
        case .bottomLeft: "Bottom left"
        case .bottomCenter: "Bottom center"
        case .bottomRight: "Bottom right"
        }
    }

    /// The places in the order a grid shows them: row by row, from the top left.
    public static let grid: [[WidgetPosition]] = [
        [.topLeft, .topCenter, .topRight], [.centerLeft, .center, .centerRight], [.bottomLeft, .bottomCenter, .bottomRight],
    ]
}

public enum WidgetCards {
    /// Every card in the person's order: the names they saved (unknown ones and repeats dropped), then any card they have not
    /// placed yet in the usual order.
    public static func order(from saved: [String]) -> [WidgetCardKind] {
        var seen = Set<WidgetCardKind>()
        var result: [WidgetCardKind] = []
        for name in saved {
            if let kind = WidgetCardKind(rawValue: name), seen.insert(kind).inserted { result.append(kind) }
        }
        for kind in WidgetCardKind.allCases where seen.insert(kind).inserted { result.append(kind) }
        return result
    }

    /// The cards that are switched on, in the person's order.
    public static func active(order saved: [String], on: [String]) -> [WidgetCardKind] {
        let enabled = Set(on.compactMap(WidgetCardKind.init(rawValue:)))
        return order(from: saved).filter { enabled.contains($0) }
    }
}
