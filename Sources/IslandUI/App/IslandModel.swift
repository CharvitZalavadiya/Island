import Foundation
import SwiftUI
import Observation
import IslandCore

public enum IslandTab: String, CaseIterable, Hashable {
    case focus, awake, clipboard, shelf, stats, camera, calendar, tasks, base64, tools, github, teams, browser, agents

    public var title: String {
        switch self {
        case .focus: "Focus"
        case .clipboard: "Clipboard"
        case .shelf: "Shelf"
        case .stats: "Stats"
        case .camera: "Camera"
        case .calendar: "Calendar"
        case .tasks: "Tasks"
        case .awake: "Awake"
        case .base64: "Base64 & Cron"
        case .tools: "Tools"
        case .github: "GitHub"
        case .teams: "Teams"
        case .browser: "Browser"
        case .agents: "Agents"
        }
    }

    /// The colour each tab wears in the tab bar when it is the one open.
    var color: Color {
        switch self {
        case .focus: IslandTheme.focus
        case .clipboard: IslandTheme.clipboard
        case .shelf: IslandTheme.download
        case .stats: IslandTheme.statCPU
        case .camera: Color.white
        case .calendar: IslandTheme.danger
        case .tasks: IslandTheme.tasks
        case .awake: IslandTheme.keepAwake
        case .base64: IslandTheme.swatch
        case .tools: IslandTheme.tools
        case .github: IslandTheme.github
        case .teams: IslandTheme.teams
        case .browser: IslandTheme.link
        case .agents: IslandTheme.agents
        }
    }

    public var symbol: String {
        switch self {
        case .focus: "timer"
        case .clipboard: "doc.on.clipboard"
        case .shelf: "tray.full"
        case .stats: "chart.bar"
        case .camera: "camera"
        case .calendar: "calendar"
        case .tasks: "checklist"
        case .awake: "cup.and.saucer.fill"
        case .base64: "textformat.abc"
        case .tools: "wrench.and.screwdriver.fill"
        case .github: "arrow.triangle.pull"
        case .teams: "bubble.left.and.bubble.right.fill"
        case .browser: "globe"
        case .agents: "sparkles"
        }
    }
}

public enum LiveActivityKind: Hashable, CaseIterable {
    case pomodoro, keepAwake, focusMode
    /// Music or a video is playing: the app's icon in a ring on the left, an equalizer on the right.
    case media
}

/// What every display's island shows alike: the live activities, the banners, the agents' count and the tab. One of these is
/// shared by the model each display has (see `IslandModel.makeDisplayModel`).
@Observable
@MainActor
final class IslandSharedState {
    var activities: Set<LiveActivityKind> = []
    var alert: EventAlert?
    var agentBanner: AgentCard?
    var agentMoreCount = 0
    var agentPendingCount = 0
    var requestedTab: IslandTab = .focus
}

/// What the island shows. With several displays each has its own island, with its own model: what belongs to one display (open or
/// closed, pinned, Max, focus mode, its size) is kept per model, and the rest (the live activities, banners, the tab, the settings)
/// is shared by all of them, so a banner, a playing track or the tab that is open looks the same on every display.
@Observable
@MainActor
public final class IslandModel {
    public var mode: IslandMode = .collapsed
    /// The tab the island shows. Asking for a tab that is switched off in Settings gives the first tab that is on instead, so
    /// the island never shows a tab the user took out (and returns to the asked-for one if it is switched on again).
    public var selectedTab: IslandTab {
        get {
            let tabs = orderedTabs
            return tabs.contains(requestedTab) ? requestedTab : (tabs.first ?? .focus)
        }
        set { requestedTab = newValue }
    }
    private var requestedTab: IslandTab {
        get { shared.requestedTab }
        set { shared.requestedTab = newValue }
    }
    /// While pinned the island stays open. Not remembered between launches, so Island never opens by surprise.
    public var isPinned = false
    /// Max mode: the open island is as big as most of the screen. It closes by itself like any open island (pin it to keep it
    /// open), and opens big again next time until Max is switched off. Not remembered between launches.
    public var isMax = false
    /// Focus mode: everything else on the screen is blurred and the island is a big card in the middle of it (not hanging from
    /// the notch). Escape or a click outside the card ends it, and the island is as it was before. Not remembered between launches.
    public var isFocusView = false
    /// The size the open island's content is laid out at: the usual size, or the Max size set by the panel controller.
    public internal(set) var contentSize: CGSize = IslandMetrics.expandedSize
    public private(set) var activities: Set<LiveActivityKind> {
        get { shared.activities }
        set { shared.activities = newValue }
    }
    /// The event the island is announcing right now, if any.
    public private(set) var alert: EventAlert? {
        get { shared.alert }
        set { shared.alert = newValue }
    }
    /// The agent request (or finished turn) the island is announcing right now, if any. `AgentsController` decides.
    public private(set) var agentBanner: AgentCard? {
        get { shared.agentBanner }
        set { shared.agentBanner = newValue }
    }
    /// The spoken command the island is showing right now (listening, the check step, the steps running, the result), if any.
    /// `VoiceController` decides. It is a banner like the agent's: it owns the pointer and a calendar alert waits for it, except
    /// a notice (`VoiceCard.isNotice`), which is information only (see `voiceSessionShows`).
    public private(set) var voice: VoiceCard?
    /// The voice banner is up for a session (listening, checking, running, or its result), not for a notice: only then does it
    /// own the pointer and make a calendar alert wait.
    public var voiceSessionShows: Bool { voice.map { !$0.isNotice } ?? false }
    /// How many other requests wait besides the one in the banner ("+2 more").
    public private(set) var agentMoreCount: Int {
        get { shared.agentMoreCount }
        set { shared.agentMoreCount = newValue }
    }
    /// How many agent requests wait for the person: the Agents tab's badge. A banner that went away still counts here.
    public private(set) var agentPendingCount: Int {
        get { shared.agentPendingCount }
        set { shared.agentPendingCount = newValue }
    }
    /// Space the expanded content leaves at the top so it clears the physical notch. Set by the panel controller.
    public var topInset: CGFloat = 0
    public let settings: SettingsStore
    private let shared: IslandSharedState

    public convenience init(settings: SettingsStore) {
        self.init(settings: settings, shared: IslandSharedState())
    }

    private init(settings: SettingsStore, shared: IslandSharedState) {
        self.settings = settings
        self.shared = shared
    }

    /// The model for another display's island: its own open or closed state, pin, Max, focus mode and size, with everything else
    /// (activities, banners, the tab, the settings) shared with this model, which the rest of the app talks to.
    public func makeDisplayModel() -> IslandModel {
        IslandModel(settings: settings, shared: shared)
    }

    /// Shows an event alert, replacing any that is showing.
    public func showAlert(_ alert: EventAlert) {
        self.alert = alert
    }

    public func dismissAlert() {
        alert = nil
    }

    /// Shows an agent card in the banner, with `more` other requests waiting behind it.
    public func showAgentBanner(_ card: AgentCard, more: Int) {
        agentBanner = card
        agentMoreCount = max(0, more)
    }

    public func dismissAgentBanner() {
        agentBanner = nil
        agentMoreCount = 0
    }

    /// Shows the voice banner with this card (replacing the one on show: there is one at a time).
    public func showVoice(_ card: VoiceCard) {
        voice = card
    }

    public func dismissVoice() {
        voice = nil
    }

    public func setAgentPendingCount(_ n: Int) {
        agentPendingCount = max(0, n)
    }

    public func setActivity(_ kind: LiveActivityKind, active: Bool) {
        if active {
            activities.insert(kind)
        } else {
            activities.remove(kind)
        }
    }

    /// Every tab in the order the user chose (see `TabOrder`), switched off or not: Settings lists these.
    public var allTabsInOrder: [IslandTab] {
        TabOrder.normalized(saved: settings.settings.tabOrder, all: IslandTab.allCases.map(\.rawValue))
            .compactMap(IslandTab.init(rawValue:))
    }

    /// The tabs the island shows: the user's order without the tabs switched off in Settings (never empty). The tab bar and
    /// the swipe both follow it.
    public var orderedTabs: [IslandTab] {
        TabOrder.shown(allTabsInOrder.map(\.rawValue), hidden: settings.settings.hiddenTabs)
            .compactMap(IslandTab.init(rawValue:))
    }

    /// Whether the island shows this tab (it is not switched off in Settings).
    public func isShown(_ tab: IslandTab) -> Bool { orderedTabs.contains(tab) }

    /// Files dropped on the island go to the Shelf, so with the Shelf tab switched off the island does not open for them.
    public var acceptsFileDrops: Bool { isShown(.shelf) }

    /// Files are being dragged toward the island: it shows the Shelf, whatever tab was open (even when it is already
    /// open or pinned), so they can be dropped straight onto it.
    public func fileDragEntered() {
        if acceptsFileDrops { selectedTab = .shelf }
    }

    /// Moves `offset` tabs along the user's order, stopping at the first and last tab.
    public func selectAdjacentTab(_ offset: Int) {
        let tabs = orderedTabs
        guard let index = tabs.firstIndex(of: selectedTab) else {
            selectedTab = tabs.first ?? .focus
            return
        }
        selectedTab = tabs[min(max(index + offset, 0), tabs.count - 1)]
    }
}
