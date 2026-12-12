import Testing
import Foundation
@testable import IslandCore

private let laptop = IslandDisplay(id: 1, hasNotch: true, isBuiltIn: true)
private let monitor = IslandDisplay(id: 2, hasNotch: false)
private let tv = IslandDisplay(id: 3, hasNotch: false)

@Test func everyDisplayGetsAnIslandHomeFirst() {
    #expect(DisplaySelection.shown(on: [laptop, monitor, tv], everyDisplay: true) == [1, 2, 3])
    #expect(DisplaySelection.shown(on: [monitor, laptop, tv], everyDisplay: true) == [1, 2, 3])
}

@Test func withTheSettingOffOnlyTheHomeDisplayHasOne() {
    #expect(DisplaySelection.shown(on: [monitor, laptop], everyDisplay: false) == [1])
    #expect(DisplaySelection.shown(on: [monitor, tv], everyDisplay: false) == [2])
}

@Test func oneDisplayOrNoneIsAsBefore() {
    #expect(DisplaySelection.shown(on: [laptop], everyDisplay: true) == [1])
    #expect(DisplaySelection.shown(on: [], everyDisplay: true).isEmpty)
    #expect(DisplaySelection.home(of: [monitor, tv])?.id == 2)
}

@Test func theSettingIsOnByDefaultAndAnOlderFileKeepsItOn() throws {
    #expect(Settings().showOnOtherDisplays)
    let older = try JSONDecoder().decode(Settings.self, from: Data(#"{"hoverOpens": false}"#.utf8))
    #expect(older.showOnOtherDisplays && !older.hoverOpens)
    var off = Settings()
    off.showOnOtherDisplays = false
    let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(off))
    #expect(!back.showOnOtherDisplays)
}

@Test func theMacsOwnScreenIsAlwaysHomeEvenWithoutANotchOrWhenItIsNotFirst() {
    // An older MacBook (no notch) with the menu bar on the external display, which the system lists first.
    let olderLaptop = IslandDisplay(id: 7, hasNotch: false, isBuiltIn: true)
    let external = IslandDisplay(id: 8, hasNotch: false)
    #expect(DisplaySelection.home(of: [external, olderLaptop])?.id == 7)
    #expect(DisplaySelection.shown(on: [external, olderLaptop], everyDisplay: false) == [7])
    #expect(DisplaySelection.shown(on: [external, olderLaptop], everyDisplay: true) == [7, 8])
    // An external display with a notch of its own does not take the place of the Mac's screen.
    let notchedExternal = IslandDisplay(id: 9, hasNotch: true)
    #expect(DisplaySelection.home(of: [notchedExternal, olderLaptop])?.id == 7)
}
