import Testing
import Foundation
import CoreGraphics
import IslandCore
@testable import IslandUI

@MainActor
private func makeModel() -> IslandModel {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("island-voice-panel-tests-\(UUID().uuidString)/settings.json")
    return IslandModel(settings: SettingsStore(store: FileStore(url: url, defaultValue: Settings())))
}

private func voice(_ phase: VoicePhase, steps: Int = 0) -> VoiceCard {
    VoiceCard(phase: phase, transcript: "open iTerm",
              steps: (0..<steps).map { VoiceStep(id: "s\($0)", title: "Step \($0)", state: .done) }, secondsLeft: nil, message: nil)
}

private func agent() -> AgentCard {
    AgentCard(id: "a", kind: .permission, session: AgentSessionInfo(sessionID: "s", cwd: "/tmp/work"), label: "work", title: "t", detail: "d",
              options: [], answerable: false, createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000))
}

// A voice session's banner owns the pointer exactly as an agent banner does; the controller passes `bannerOwnsPointer` (true
// for a session's card, not for a notice) as `hasAgentBanner`, so these are the three statics' existing meanings for a banner
// that is showing.
@Test func aVoiceBannerLetsClicksReachItsButtonsAndHoverDoesNotOpenTheIsland() {
    for mode in [IslandMode.collapsed, .expanded] {
        for focus in [false, true] {
            #expect(IslandPanelController.shouldInterceptMouse(mode: mode, isFocusView: focus, hasAgentBanner: true) == false,
                    "\(mode) focus \(focus): the banner's buttons must get their clicks")
        }
    }
    #expect(IslandPanelController.hoverMayOpen(hasAgentBanner: true) == false)
    #expect(IslandPanelController.clickAction(mode: .collapsed, hasAlert: false, hasAgentBanner: true) == .nothing)
    #expect(IslandPanelController.clickAction(mode: .collapsed, hasAlert: true, hasAgentBanner: true) == .nothing,
            "a click on the banner never dismisses a calendar alert behind it")
}

@Test @MainActor func theControllerTreatsAVoiceBannerLikeAnAgentBannerForThePointer() {
    let model = makeModel()
    #expect(IslandPanelController.bannerOwnsPointer(model) == false)
    model.showAgentBanner(agent(), more: 0)
    #expect(IslandPanelController.bannerOwnsPointer(model))
    model.dismissAgentBanner()
    #expect(IslandPanelController.bannerOwnsPointer(model) == false)
    model.showVoice(voice(.listening))
    #expect(IslandPanelController.bannerOwnsPointer(model), "a voice banner alone owns the pointer")
    model.dismissVoice()
    #expect(IslandPanelController.bannerOwnsPointer(model) == false)
}

@Test @MainActor func aVoiceBannerIsSizedBeforeAnAgentBanner() {
    let model = makeModel()
    #expect(IslandPanelController.bannerSize(for: model) == nil)

    model.showAgentBanner(agent(), more: 0)
    #expect(IslandPanelController.bannerSize(for: model) == NotchGeometry.agentBannerSize(for: agent()))

    // Both showing: the voice banner wins the frame.
    let card = voice(.working, steps: 3)
    model.showVoice(card)
    #expect(IslandPanelController.bannerSize(for: model) == NotchGeometry.voiceBannerSize(for: card))
    #expect(IslandPanelController.bannerSize(for: model) != NotchGeometry.agentBannerSize(for: agent()))

    // The agent banner comes back when the voice banner goes.
    model.dismissVoice()
    #expect(IslandPanelController.bannerSize(for: model) == NotchGeometry.agentBannerSize(for: agent()))
    model.dismissAgentBanner()
    #expect(IslandPanelController.bannerSize(for: model) == nil)
}
