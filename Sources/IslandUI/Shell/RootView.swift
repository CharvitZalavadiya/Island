import SwiftUI
import IslandCore

enum IslandMetrics {
    /// Wide enough for every tab icon (14 at 28 pt, with the Max, Focus, pin and gear buttons) with a little to spare: the tab
    /// bar needs 546 pt of the content width, which is this width less the side padding (556 pt).
    static let expandedSize = CGSize(width: 620, height: 330)
    /// The side of a tool tile on the Tools tab: the same as a mascot tile in the Focus tab.
    static let toolTile: CGFloat = 42
}

/// The content for a tab.
@MainActor
@ViewBuilder
func tabView(for tab: IslandTab, services: IslandServices) -> some View {
    switch tab {
    case .focus:
        FocusTab(services: services)
    case .clipboard:
        ClipboardTab(controller: services.clipboard)
    case .shelf:
        ShelfTab(controller: services.shelf)
    case .stats:
        StatsTab(sampler: services.stats, mixer: services.mixer)
    case .camera:
        CameraTab(controller: services.camera, preview: services.cameraPreview)
    case .calendar:
        CalendarTab(controller: services.calendar)
    case .tasks:
        TasksTab(controller: services.tasks, todoist: services.todoist, settings: services.settings)
    case .awake:
        AwakeTab(services: services)
    case .base64:
        TextToolsTab(controller: services.textTools)
    case .github:
        GitHubTab(controller: services.github)
    case .teams:
        TeamsTab(controller: services.teams)
    case .browser:
        BrowserTab(controller: services.browser, appLock: services.appLock)
    case .agents:
        AgentsTab(controller: services.agents)
    case .tools:
        ToolsTab(controller: services.tools, nowPlaying: services.nowPlaying, trackpad: services.trackpad, appLock: services.appLock, widgets: services.widgets, settings: services.settings)
    }
}

/// The one banner the island shows at a time, and which goes first when more than one is set: the voice banner (the person has
/// just spoken, and the check step counts down), then an agent's banner, then a calendar alert. The closed island, the open island
/// and the focus card all choose with this, and the panel sizes the closed island in the same order
/// (`IslandPanelController.bannerSize(for:)`), so nothing ever covers the voice banner.
enum IslandBanner: Equatable {
    case voice(VoiceCard)
    case agent(AgentCard)
    case alert(EventAlert)

    /// The one banner the island shows: a voice session's, then an agent's, then a calendar alert, then a voice notice (only
    /// information, so anything else comes first). `IslandPanelController` sizes the closed island by the same order.
    @MainActor
    static func shown(in model: IslandModel) -> IslandBanner? {
        if let card = model.voice, !card.isNotice { return .voice(card) }
        if let card = model.agentBanner { return .agent(card) }
        if let alert = model.alert { return .alert(alert) }
        if let card = model.voice { return .voice(card) }
        return nil
    }

    /// What of `shown` sits over the open island (or the focus card): all but a voice notice, which stays behind the open island
    /// rather than cover its top (it shows again if the island closes before it has gone).
    static func overOpenIsland(_ shown: IslandBanner?) -> IslandBanner? {
        if case .voice(let card)? = shown, card.isNotice { return nil }
        return shown
    }
}

struct RootView: View {
    @Bindable var model: IslandModel
    let services: IslandServices
    /// The agent banner's click gate. One for the island's whole life, shared by the closed island's banner and the open
    /// island's (or the focus card's): only one of them shows at a time, and each shuts it as it appears.
    @State private var agentGate = AnswerGate()

    var body: some View {
        if model.isFocusView {
            focusCard
        } else {
            islandBody
        }
    }

    /// Focus mode: the island as a big rounded card, not hanging from the notch. Everything around it is blurred by the panel
    /// controller's backdrop; the card's own black fill and thin edge keep it clear of that.
    private var focusCard: some View {
        FocusCard(size: model.contentSize) {
            VStack(spacing: 10) {
                TabBar(model: model, openSettings: openSettings, updateVersion: services.update.availableVersion?.description)
                tabView(for: model.selectedTab, services: services)
            }
        }
        .overlay(alignment: .top) { openAlert(topPadding: 30) }
        .preferredColorScheme(.dark)
    }

    /// The settings window opens behind the focus card, so focus mode ends first.
    private func openSettings() {
        model.isFocusView = false
        services.showSettings()
    }

    /// An agent's banner, wired to the controller, for the card the model shows.
    private func agentBanner(_ card: AgentCard) -> AgentBanner {
        AgentBanner.wired(card: card, more: model.agentMoreCount, gate: agentGate, agents: services.agents, model: model)
    }

    /// The voice banner, wired to the voice controller.
    private func voiceBanner(_ card: VoiceCard) -> VoiceBanner {
        VoiceBanner.wired(card: card, voice: services.voice)
    }

    /// A banner that arrives while the island is open (or the focus card shows) sits over the top of it, in the order of
    /// `IslandBanner`: the voice banner, then an agent's (a calendar alert waits for both, see `AlertScheduler`); a voice notice
    /// stays behind (`IslandBanner.overOpenIsland`). A click on either away from its buttons does nothing; clicking a calendar
    /// alert dismisses it.
    @ViewBuilder
    private func openAlert(topPadding: CGFloat) -> some View {
        if let shown = IslandBanner.overOpenIsland(IslandBanner.shown(in: model)) {
            switch shown {
            case .voice(let card):
                voiceBanner(card).inOpenIsland(topPadding: topPadding)
            case .agent(let card):
                agentBanner(card).inOpenIsland(topPadding: topPadding)
            case .alert(let banner):
                AlertBanner(alert: banner, onJoin: { join($0) })
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(width: 340)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.13)))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.12), lineWidth: 1))
                    .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
                    .padding(.top, topPadding)
                    .contentShape(Rectangle())
                    .onTapGesture { services.alerts.dismissNow() }
            }
        }
    }

    @ViewBuilder
    private var islandBody: some View {
        let expanded = model.mode == .expanded
        // While the person speaks, an agent asks or an event is announced, the closed island is a small banner, shaped like the
        // open one.
        let shown = IslandBanner.shown(in: model)
        let radii = (expanded || shown != nil) ? NotchShape.expanded : NotchShape.collapsed
        ZStack(alignment: .top) {
            NotchShape(topRadius: radii.top, bottomRadius: radii.bottom)
                .fill(Color.black)
                .animation(.easeInOut(duration: 0.2), value: expanded)
            if expanded {
                VStack(spacing: 10) {
                    TabBar(model: model, openSettings: openSettings, updateVersion: services.update.availableVersion?.description)
                    tabView(for: model.selectedTab, services: services)
                }
                .padding(.top, model.topInset + 6)
                .padding(.horizontal, 18 + radii.top)
                .padding(.bottom, 18)
                // Laid out once at the final size, whatever size the window is at this moment, and revealed as the
                // window grows. Letting SwiftUI re-flow a whole tab at every step of the growth is what made opening
                // jerky; closing never had the problem because the small wings are cheap to lay out.
                .frame(width: model.contentSize.width, height: model.contentSize.height, alignment: .top)
                .transition(.opacity)
            } else if let shown {
                switch shown {
                case .voice(let card):
                    // Like an agent's banner: the panel lets clicks through to its buttons, hovering is still the panel's. A notice
                    // has no buttons: the panel takes its clicks, as for a calendar alert (`IslandPanelController.clickAction`).
                    voiceBanner(card).inClosedIsland(topInset: model.topInset)
                case .agent(let card):
                    // The panel lets clicks through to its buttons while it shows (see `IslandPanelController.shouldInterceptMouse`);
                    // hovering is still the panel's.
                    agentBanner(card).inClosedIsland(topInset: model.topInset)
                case .alert(let banner):
                    // Clicks and hovering are handled by the panel (it catches the pointer while the island is closed).
                    AlertBanner(alert: banner, onJoin: { join($0) })
                        .padding(.top, model.topInset + 4)
                        .padding(.horizontal, 20 + radii.top)
                        .padding(.bottom, 8)
                }
            } else {
                WingsView(activities: model.activities, services: services)
                    .padding(.horizontal, radii.top)
                    .frame(maxHeight: .infinity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: expanded)
        .overlay(alignment: .top) {
            if expanded { openAlert(topPadding: model.topInset + 6) }
        }
        .preferredColorScheme(.dark)
    }

    /// Join was pressed on an event banner: open the meeting, and the banner has done its job.
    private func join(_ link: MeetingLink) {
        JoinButton.open(link)
        services.alerts.dismissNow()
    }
}

/// The look of focus mode's card: black like the island, rounded all round, with a thin edge to keep it clear of the blur behind.
struct FocusCard<Content: View>: View {
    let size: CGSize
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            shape.strokeBorder(.white.opacity(0.14), lineWidth: 1)
            content
                // The card itself hangs below the notch (the panel controller sizes it so), so this is just the usual padding.
                .padding(.top, 20)
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
                .frame(width: size.width, height: size.height, alignment: .top)
        }
        .frame(width: size.width, height: size.height)
    }
}
