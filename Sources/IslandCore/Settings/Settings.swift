import Foundation

public struct Settings: Codable, Equatable {
    public var hoverOpens = true
    /// With more than one display, every display has an island of its own at its top center (see `DisplaySelection`). Off keeps
    /// it on the display with the notch (or the first one).
    public var showOnOtherDisplays = true
    public var collapseDelay: TimeInterval = 0.4
    public var mascotID = "ghost"
    public var shuffleMascots = false
    public var focusMinutes = 25
    public var shortBreakMinutes = 5
    public var longBreakMinutes = 15
    public var longBreakEvery = 4
    public var autoChain = false
    public var launchAtLogin = false
    /// Tab ids in the user's order. Empty means the default order; ids that are missing or unknown are tolerated.
    public var tabOrder: [String] = []
    /// Ids of the tabs switched off in Settings: the island does not show them. Empty means every tab is on, and a tab that is
    /// not mentioned here is on, so a tab added by a later version appears by itself.
    public var hiddenTabs: [String] = []
    public var cameraMirrored = true
    /// Island makes a short sound when the Mac locks (or the screen saver starts) and when it unlocks.
    public var lockSounds = true
    /// The background sound on the Focus tab and how loud it plays (0 to 1).
    public var ambientSound = AmbientSound.rain.rawValue
    public var ambientVolume = 0.5
    /// While music or a video plays, the minimal view (the wings beside the notch) shows the app's icon with the track's
    /// progress, and a little animated equalizer.
    public var mediaInMinimalView = true
    /// Edge gestures on the trackpad (the Trackpad tool). On from the start, and the person can switch them off: while one is going
    /// on the pointer is held still.
    public var trackpadEnabled = true
    /// What sliding one finger along each edge does, by edge name ("left", "right", "top", "bottom") to action name ("off",
    /// "volume", "brightness", "keyboardBrightness", "seek"). An edge that is missing or has an unknown action keeps its default.
    public var trackpadActions: [String: String] = [:]
    /// The edges whose direction is turned round (names, as above).
    public var trackpadReversedEdges: [String] = []
    /// How wide the strip along each edge is, in millimetres.
    public var trackpadEdgeMM = TrackpadDefaults.edgeMM
    /// How far one slide goes: 1 means a slide along a whole edge covers the whole range.
    public var trackpadSensitivity = TrackpadDefaults.sensitivity
    /// Tapping the trackpad with three or four fingers, twice or three times, does what the person chose for that tap. On from the
    /// start, and the person can switch it off; nothing is assigned until they choose.
    public var trackpadTapsEnabled = true
    /// What each tap does, by tap ("3-2" is three fingers, two taps) to action name. A tap that is missing does nothing.
    public var trackpadTapActions: [String: String] = [:]
    /// For the "open an app" action: where the app is, by tap.
    public var trackpadTapApps: [String: String] = [:]
    /// For the "run a Shortcut" action: the Shortcut's name, by tap.
    public var trackpadTapShortcuts: [String: String] = [:]
    /// App lock (the Tools tab): the apps in `appLockApps` ask for Touch ID or the password when they are opened. It only works while
    /// Island runs: quitting Island ends it. Off from the start, and it cannot be turned on until a password is set.
    public var appLockEnabled = false
    /// The apps it guards, by bundle identifier, and the names to show for them (the app may not be installed any more).
    public var appLockApps: [String] = []
    public var appLockNames: [String: String] = [:]
    /// When an app asks again after it was opened ("everyTime", "oneMinute", "fiveMinutes", "fifteenMinutes", "whenAppQuits"). This is
    /// only what an app falls back to when it has no delay of its own in `appLockDelays` (apps locked before each had its own).
    public var appLockRelock = AppLockRelock.everyTime.rawValue
    /// The websites it guards, by host name ("web.whatsapp.com"): they ask in Island's browser, and cover the hosts under them too.
    public var appLockSites: [String] = []
    /// How long each app (by bundle identifier) or website (by host name) may be left before it asks again: seconds, 0 for every time,
    /// -1 for never because of time. See `AppLockDelay`.
    public var appLockDelays: [String: Int] = [:]
    public var appLockSiteDelays: [String: Int] = [:]
    /// Touch ID is tried first, where this Mac has it.
    public var appLockTouchID = true
    /// The widget cards (the Tools tab's *Widgets*): shown over the Mac's lock screen while it is locked. On from the start.
    public var widgetsEnabled = true
    /// The cards in the person's order, and which of them are switched on (see `WidgetCards`). To begin with the ones that only show
    /// when they have something to say: what is playing, keep awake and the Focus timer. The ones that can show private titles, and the
    /// one that is always there (the system), are for the person to switch on.
    public var widgetCardOrder: [String] = []
    public var widgetCardsOn: [String] = [WidgetCardKind.nowPlaying, .keepAwake, .focusTimer].map(\.rawValue)
    public var widgetPosition = WidgetPosition.bottomCenter.rawValue
    /// Look lyrics up for the song that is playing (this sends its title, artist, album and length to lrclib.net). Off from the start.
    public var widgetLyrics = false
    /// Show what is private (event and task titles) on the lock screen too. Off from the start: only times and counts show.
    public var widgetShowDetails = false
    /// Voice assistant (double-tap Control, then speak): off from the start, so nothing listens until the person turns it on.
    public var voiceEnabled = false
    /// The folder a spoken request starts its Claude session in (a path). Empty means none chosen yet.
    public var voiceFolder = ""
    /// Which tasks the Tasks tab shows: "local" (Island's own list) or "todoist".
    public var tasksSource = "local"
    /// Island looks for a newer version on GitHub now and then (at most about once a day) and says so in Settings.
    public var checkForUpdates = true
    /// When Island last asked GitHub for the newest version.
    public var lastUpdateCheck: Date?

    public static let focusMinutesRange = 1...180
    public static let shortBreakMinutesRange = 1...60
    public static let longBreakMinutesRange = 1...120

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case hoverOpens, showOnOtherDisplays, collapseDelay, mascotID, shuffleMascots, focusMinutes, shortBreakMinutes, longBreakMinutes
        case longBreakEvery, autoChain, launchAtLogin, tabOrder, hiddenTabs, cameraMirrored, lockSounds, ambientSound, ambientVolume
        case mediaInMinimalView, tasksSource, checkForUpdates, lastUpdateCheck
        case trackpadEnabled, trackpadActions, trackpadReversedEdges, trackpadEdgeMM, trackpadSensitivity
        case trackpadTapsEnabled, trackpadTapActions, trackpadTapApps, trackpadTapShortcuts
        case appLockEnabled, appLockApps, appLockNames, appLockRelock, appLockTouchID
        case appLockSites, appLockDelays, appLockSiteDelays
        // The first two are saved under new names: the widgets were first off by default, and a file written then must not keep them off.
        case widgetsEnabled = "widgetBoardOn", widgetCardsOn = "widgetCardsChosen"
        case widgetCardOrder, widgetPosition, widgetLyrics, widgetShowDetails
        case voiceEnabled, voiceFolder
    }

    /// Every key is optional, so a settings file written by an older Island (which had fewer keys) keeps the user's
    /// values instead of being thrown away, and a value outside its sensible range is pulled back inside it.
    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hoverOpens = try values.decodeIfPresent(Bool.self, forKey: .hoverOpens) ?? hoverOpens
        showOnOtherDisplays = try values.decodeIfPresent(Bool.self, forKey: .showOnOtherDisplays) ?? showOnOtherDisplays
        collapseDelay = Self.clamp(
            try values.decodeIfPresent(TimeInterval.self, forKey: .collapseDelay) ?? collapseDelay, 0.1...2)
        mascotID = try values.decodeIfPresent(String.self, forKey: .mascotID) ?? mascotID
        shuffleMascots = try values.decodeIfPresent(Bool.self, forKey: .shuffleMascots) ?? shuffleMascots
        focusMinutes = Self.clamp(
            try values.decodeIfPresent(Int.self, forKey: .focusMinutes) ?? focusMinutes, Self.focusMinutesRange)
        shortBreakMinutes = Self.clamp(
            try values.decodeIfPresent(Int.self, forKey: .shortBreakMinutes) ?? shortBreakMinutes, Self.shortBreakMinutesRange)
        longBreakMinutes = Self.clamp(
            try values.decodeIfPresent(Int.self, forKey: .longBreakMinutes) ?? longBreakMinutes, Self.longBreakMinutesRange)
        longBreakEvery = Self.clamp(try values.decodeIfPresent(Int.self, forKey: .longBreakEvery) ?? longBreakEvery, 2...10)
        autoChain = try values.decodeIfPresent(Bool.self, forKey: .autoChain) ?? autoChain
        launchAtLogin = try values.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? launchAtLogin
        tabOrder = try values.decodeIfPresent([String].self, forKey: .tabOrder) ?? tabOrder
        hiddenTabs = try values.decodeIfPresent([String].self, forKey: .hiddenTabs) ?? hiddenTabs
        cameraMirrored = try values.decodeIfPresent(Bool.self, forKey: .cameraMirrored) ?? cameraMirrored
        lockSounds = try values.decodeIfPresent(Bool.self, forKey: .lockSounds) ?? lockSounds
        ambientSound = try values.decodeIfPresent(String.self, forKey: .ambientSound) ?? ambientSound
        ambientVolume = Self.clamp(try values.decodeIfPresent(Double.self, forKey: .ambientVolume) ?? ambientVolume, 0...1)
        mediaInMinimalView = try values.decodeIfPresent(Bool.self, forKey: .mediaInMinimalView) ?? mediaInMinimalView
        tasksSource = try values.decodeIfPresent(String.self, forKey: .tasksSource) ?? tasksSource
        checkForUpdates = try values.decodeIfPresent(Bool.self, forKey: .checkForUpdates) ?? checkForUpdates
        lastUpdateCheck = try values.decodeIfPresent(Date.self, forKey: .lastUpdateCheck)
        trackpadEnabled = try values.decodeIfPresent(Bool.self, forKey: .trackpadEnabled) ?? trackpadEnabled
        trackpadActions = try values.decodeIfPresent([String: String].self, forKey: .trackpadActions) ?? trackpadActions
        trackpadReversedEdges = try values.decodeIfPresent([String].self, forKey: .trackpadReversedEdges) ?? trackpadReversedEdges
        trackpadEdgeMM = Self.clamp(
            try values.decodeIfPresent(Double.self, forKey: .trackpadEdgeMM) ?? trackpadEdgeMM, TrackpadDefaults.edgeMMRange)
        trackpadSensitivity = Self.clamp(
            try values.decodeIfPresent(Double.self, forKey: .trackpadSensitivity) ?? trackpadSensitivity, TrackpadDefaults.sensitivityRange)
        trackpadTapsEnabled = try values.decodeIfPresent(Bool.self, forKey: .trackpadTapsEnabled) ?? trackpadTapsEnabled
        trackpadTapActions = try values.decodeIfPresent([String: String].self, forKey: .trackpadTapActions) ?? trackpadTapActions
        trackpadTapApps = try values.decodeIfPresent([String: String].self, forKey: .trackpadTapApps) ?? trackpadTapApps
        trackpadTapShortcuts = try values.decodeIfPresent([String: String].self, forKey: .trackpadTapShortcuts) ?? trackpadTapShortcuts
        appLockEnabled = try values.decodeIfPresent(Bool.self, forKey: .appLockEnabled) ?? appLockEnabled
        appLockApps = try values.decodeIfPresent([String].self, forKey: .appLockApps) ?? appLockApps
        appLockNames = try values.decodeIfPresent([String: String].self, forKey: .appLockNames) ?? appLockNames
        appLockRelock = try values.decodeIfPresent(String.self, forKey: .appLockRelock) ?? appLockRelock
        appLockTouchID = try values.decodeIfPresent(Bool.self, forKey: .appLockTouchID) ?? appLockTouchID
        appLockSites = try values.decodeIfPresent([String].self, forKey: .appLockSites) ?? appLockSites
        appLockDelays = try values.decodeIfPresent([String: Int].self, forKey: .appLockDelays) ?? appLockDelays
        appLockSiteDelays = try values.decodeIfPresent([String: Int].self, forKey: .appLockSiteDelays) ?? appLockSiteDelays
        widgetsEnabled = try values.decodeIfPresent(Bool.self, forKey: .widgetsEnabled) ?? widgetsEnabled
        widgetCardOrder = try values.decodeIfPresent([String].self, forKey: .widgetCardOrder) ?? widgetCardOrder
        widgetCardsOn = try values.decodeIfPresent([String].self, forKey: .widgetCardsOn) ?? widgetCardsOn
        widgetPosition = try values.decodeIfPresent(String.self, forKey: .widgetPosition) ?? widgetPosition
        widgetLyrics = try values.decodeIfPresent(Bool.self, forKey: .widgetLyrics) ?? widgetLyrics
        widgetShowDetails = try values.decodeIfPresent(Bool.self, forKey: .widgetShowDetails) ?? widgetShowDetails
        voiceEnabled = try values.decodeIfPresent(Bool.self, forKey: .voiceEnabled) ?? voiceEnabled
        voiceFolder = try values.decodeIfPresent(String.self, forKey: .voiceFolder) ?? voiceFolder
    }

    /// What sliding along `edge` does: the saved choice, or the default for that edge.
    public func trackpadAction(for edge: TrackpadEdge) -> TrackpadAction {
        trackpadActions[edge.rawValue].flatMap(TrackpadAction.init(rawValue:)) ?? TrackpadDefaults.actions[edge] ?? .off
    }

    /// When a locked app asks again: the saved choice, or every time (an unknown name is every time too: the safe way round).
    public var appLockRelockChoice: AppLockRelock { AppLockRelock(rawValue: appLockRelock) ?? .everyTime }

    /// When the app with this bundle identifier asks again: its own delay, or else the older one-for-all choice.
    public func appLockDelay(forApp id: String) -> AppLockDelay {
        appLockDelays[id].map(AppLockDelay.init(stored:)) ?? AppLockDelay(appLockRelockChoice)
    }

    /// When this website (by its entry) asks again: its own delay, or else one minute.
    public func appLockDelay(forSite entry: String) -> AppLockDelay {
        appLockSiteDelays[entry].map(AppLockDelay.init(stored:)) ?? .standard
    }

    /// Where the widget board sits (an unknown name is the middle of the bottom edge).
    public var widgetPositionChoice: WidgetPosition { WidgetPosition(rawValue: widgetPosition) ?? .bottomCenter }

    /// The cards that are on, in the person's order.
    public var widgetActiveCards: [WidgetCardKind] { WidgetCards.active(order: widgetCardOrder, on: widgetCardsOn) }

    public func trackpadIsReversed(_ edge: TrackpadEdge) -> Bool { trackpadReversedEdges.contains(edge.rawValue) }

    /// The edges that do something (not "off").
    public var trackpadActiveEdges: Set<TrackpadEdge> {
        Set(TrackpadEdge.allCases.filter { trackpadAction(for: $0) != .off })
    }

    /// What this tap does: the saved choice, or nothing.
    public func trackpadTapAction(for trigger: TrackpadTapTrigger) -> TrackpadTapAction {
        trackpadTapActions[trigger.id].flatMap(TrackpadTapAction.init(rawValue:)) ?? .none
    }

    /// The app chosen for this tap (for the "open an app" action).
    public func trackpadTapApp(for trigger: TrackpadTapTrigger) -> String? {
        trackpadTapApps[trigger.id].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The Shortcut chosen for this tap (for the "run a Shortcut" action).
    public func trackpadTapShortcut(for trigger: TrackpadTapTrigger) -> String? {
        trackpadTapShortcuts[trigger.id].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The taps that do something right now: none while tapping is switched off.
    public var trackpadWantedTaps: Set<TrackpadTapTrigger> {
        trackpadTapsEnabled ? Set(TrackpadTapTrigger.all.filter { trackpadTapAction(for: $0) != .none }) : []
    }

    private static func clamp<T: Comparable>(_ value: T, _ range: ClosedRange<T>) -> T {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
