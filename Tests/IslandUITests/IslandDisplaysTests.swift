import Testing
import Foundation
import IslandCore
@testable import IslandUI

// With several displays each has its own island: its own open or closed state, and everything else shared.

private func makeSettings(_ settings: Settings = Settings()) -> SettingsStore {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("island-displays-\(UUID().uuidString).json")
    return SettingsStore(store: FileStore(url: url, defaultValue: settings))
}

@MainActor private final class FakeIsland: DisplayIsland {
    let id: UInt32
    let model: IslandModel
    private(set) var shown = 0
    private(set) var shutDown = 0
    init(id: UInt32, model: IslandModel) { self.id = id; self.model = model }
    private(set) var refreshed = 0
    func show() { shown += 1 }
    func refresh() { refreshed += 1 }
    func shutdown() { shutDown += 1 }
    var isOpen: Bool { model.mode == .expanded }
}

@MainActor private final class Rig {
    @MainActor final class Box {
        var displays: [IslandDisplay] = []
        var made: [FakeIsland] = []
    }
    let model = IslandModel(settings: makeSettings())
    let box = Box()
    let controller: IslandDisplaysController

    init(_ displays: [IslandDisplay]) {
        let box = self.box
        box.displays = displays
        controller = IslandDisplaysController(model: model, displays: { box.displays }, makeIsland: { id, displayModel in
            let island = FakeIsland(id: id, model: displayModel)
            box.made.append(island)
            return island
        })
    }
    var madeIslands: [FakeIsland] { box.made }
    func connect(_ displays: [IslandDisplay]) { box.displays = displays; controller.reconcile() }
}

private let laptop = IslandDisplay(id: 1, hasNotch: true, isBuiltIn: true)
private let monitor = IslandDisplay(id: 2, hasNotch: false)

@Test @MainActor func everyConnectedDisplayGetsAnIslandOfItsOwn() {
    let rig = Rig([laptop, monitor])
    rig.controller.start()
    #expect(rig.madeIslands.map(\.id) == [1, 2])
    #expect(rig.madeIslands.allSatisfy { $0.shown == 1 })
    #expect(Set(rig.controller.islands.keys) == [1, 2])
    rig.controller.shutdown()
}

@Test @MainActor func plugInADisplayAndItGetsAnIslandUnplugItAndItLosesIt() {
    let rig = Rig([laptop])
    rig.controller.start()
    #expect(rig.madeIslands.map(\.id) == [1])
    rig.connect([laptop, monitor])
    #expect(rig.madeIslands.map(\.id) == [1, 2])
    #expect(rig.madeIslands[0].shown == 1, "the island that was there is left alone")
    rig.connect([laptop])
    #expect(rig.madeIslands[1].shutDown == 1)
    #expect(rig.madeIslands[0].shutDown == 0)
    #expect(Set(rig.controller.islands.keys) == [1])
    // Plugged in again, it gets a new one.
    rig.connect([laptop, monitor])
    #expect(rig.madeIslands.map(\.id) == [1, 2, 2])
    rig.controller.shutdown()
}

@Test @MainActor func reconcilingAgainChangesNothing() {
    let rig = Rig([laptop, monitor])
    rig.controller.start()
    rig.controller.reconcile()
    rig.controller.reconcile()
    #expect(rig.madeIslands.count == 2)
    #expect(rig.madeIslands.allSatisfy { $0.shutDown == 0 })
    rig.controller.shutdown()
}

@Test @MainActor func theSettingTurnedOffKeepsOnlyTheHomeDisplayAndOnBringsTheOthersBack() async {
    let rig = Rig([laptop, monitor])
    rig.controller.start()
    rig.model.settings.update { $0.showOnOtherDisplays = false }
    for _ in 0..<500 where rig.controller.islands.count != 1 { try? await Task.sleep(nanoseconds: 10_000_000) }
    #expect(Set(rig.controller.islands.keys) == [1])
    #expect(rig.madeIslands[1].shutDown == 1)
    rig.model.settings.update { $0.showOnOtherDisplays = true }
    for _ in 0..<500 where rig.controller.islands.count != 2 { try? await Task.sleep(nanoseconds: 10_000_000) }
    #expect(Set(rig.controller.islands.keys) == [1, 2])
    rig.controller.shutdown()
}

@Test @MainActor func openingOneDisplaysIslandLeavesTheOthersClosed() {
    let rig = Rig([laptop, monitor])
    rig.controller.start()
    let first = rig.controller.model(for: 1)!
    let second = rig.controller.model(for: 2)!
    first.mode = .expanded
    first.isPinned = true
    first.isMax = true
    #expect(second.mode == .collapsed && !second.isPinned && !second.isMax)
    second.isFocusView = true
    #expect(!first.isFocusView)
    rig.controller.shutdown()
}

@Test @MainActor func whatTheIslandShowsIsTheSameOnEveryDisplay() {
    let rig = Rig([laptop, monitor])
    rig.controller.start()
    let first = rig.controller.model(for: 1)!
    let second = rig.controller.model(for: 2)!
    // Set through the model the rest of the app talks to, and seen by every display's island.
    rig.model.setActivity(.pomodoro, active: true)
    rig.model.setActivity(.media, active: true)
    #expect(first.activities == [.pomodoro, .media] && second.activities == [.pomodoro, .media])
    rig.model.setActivity(.media, active: false)
    #expect(first.activities == [.pomodoro] && second.activities == [.pomodoro])
    rig.model.setAgentPendingCount(3)
    #expect(first.agentPendingCount == 3 && second.agentPendingCount == 3)
    // The tab is one tab: choosing it on one display (or dragging files, which asks for the Shelf) shows it on the other.
    first.selectedTab = .tasks
    #expect(second.selectedTab == .tasks && rig.model.selectedTab == .tasks)
    second.fileDragEntered()
    #expect(first.selectedTab == .shelf)
    rig.controller.shutdown()
}

@Test @MainActor func aBannerShowsOnEveryDisplayAndGoesFromAll() {
    let rig = Rig([laptop, monitor])
    rig.controller.start()
    let first = rig.controller.model(for: 1)!
    let second = rig.controller.model(for: 2)!
    let alert = EventAlert(eventID: "e", title: "Standup", start: Date().addingTimeInterval(60), colorHex: nil)
    rig.model.showAlert(alert)
    #expect(first.alert?.title == "Standup" && second.alert?.title == "Standup")
    second.dismissAlert()
    #expect(first.alert == nil && rig.model.alert == nil)
    rig.controller.shutdown()
}

@Test @MainActor func aSingleModelWorksAsBefore() {
    let model = IslandModel(settings: makeSettings())
    model.setActivity(.keepAwake, active: true)
    model.selectedTab = .github
    model.mode = .expanded
    #expect(model.activities == [.keepAwake] && model.selectedTab == .github && model.mode == .expanded)
}

@Test @MainActor func theIslandsThatStayAreCheckedWhenTheDisplaysChange() {
    let rig = Rig([laptop])
    rig.controller.start()
    let before = rig.madeIslands[0].refreshed
    rig.connect([laptop, monitor])
    #expect(rig.madeIslands[0].refreshed == before + 1)
    rig.controller.shutdown()
}

@Test @MainActor func theMacsOwnDisplayKeepsItsIslandWhateverElseHappens() async {
    // The setting off, an external display listed first, and then the external display unplugged: the Mac's screen has one throughout.
    let rig = Rig([monitor, laptop])
    rig.controller.start()
    rig.model.settings.update { $0.showOnOtherDisplays = false }
    for _ in 0..<500 where rig.controller.islands.count != 1 { try? await Task.sleep(nanoseconds: 10_000_000) }
    #expect(Set(rig.controller.islands.keys) == [1])
    rig.connect([laptop])
    #expect(Set(rig.controller.islands.keys) == [1])
    #expect(rig.madeIslands.filter { $0.id == 1 }.allSatisfy { $0.shutDown == 0 })
    rig.controller.shutdown()
}
