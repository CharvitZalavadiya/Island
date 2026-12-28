import AppKit
import Testing
import IslandCore
@testable import IslandUI

// How raw modifier flags and key events become the `ControlTapDetector`'s inputs. `ControlKeyMonitor`'s real monitors need the
// Input Monitoring permission, so this is the part that is tried without them, including with the real detector behind it.

private typealias Input = ControlTapDetector.Input

@Test func controlAloneGoesDownAndUp() {
    var interpreter = ControlFlagsInterpreter()
    #expect(interpreter.inputs(forFlags: [.control]) == [.controlDown])
    #expect(interpreter.inputs(forFlags: []) == [.controlUp])
}

@Test func theKeyboardsOwnFlagBitsAreIgnored() {
    // The hardware reports extra bits (non-coalesced device flags, the numeric-pad flag, help); only the five modifiers count.
    var interpreter = ControlFlagsInterpreter()
    let noisy = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.control.rawValue | 0x2001 | NSEvent.ModifierFlags.numericPad.rawValue)
    #expect(interpreter.inputs(forFlags: noisy) == [.controlDown])
    #expect(interpreter.inputs(forFlags: NSEvent.ModifierFlags(rawValue: 0x100)) == [.controlUp])
}

@Test func anotherModifierWithControlIsOtherKeyNeverControlDown() {
    for other: NSEvent.ModifierFlags in [.shift, .option, .command, .function] {
        var interpreter = ControlFlagsInterpreter()
        // Control first, then the other modifier.
        #expect(interpreter.inputs(forFlags: [.control]) == [.controlDown])
        #expect(interpreter.inputs(forFlags: [.control, other]) == [.otherKey])
        // Released together: the press ends (so the detector's press cannot leak into the next tap).
        #expect(interpreter.inputs(forFlags: []) == [.otherKey, .controlUp])

        // The other modifier first, then Control.
        var reverse = ControlFlagsInterpreter()
        #expect(reverse.inputs(forFlags: [other]) == [.otherKey])
        let second = reverse.inputs(forFlags: [other, .control])
        #expect(second == [.otherKey])
        #expect(!second.contains(.controlDown))
    }
}

@Test func releasingTheOtherModifierFirstDoesNotRestoreTheTap() {
    var interpreter = ControlFlagsInterpreter()
    _ = interpreter.inputs(forFlags: [.control])
    _ = interpreter.inputs(forFlags: [.control, .shift])
    // Shift goes up while Control stays: still a spoiled press, and not a fresh controlDown.
    #expect(interpreter.inputs(forFlags: [.control]) == [.otherKey])
    #expect(interpreter.inputs(forFlags: []) == [.controlUp])
}

@Test func capsLockCountsAsAnotherKeyButItsStateDoesNot() {
    var interpreter = ControlFlagsInterpreter()
    // Caps Lock already on: Control alone is still a tap.
    #expect(interpreter.inputs(forFlags: [.capsLock]) == [.otherKey])
    #expect(interpreter.inputs(forFlags: [.capsLock, .control]) == [.controlDown])
    #expect(interpreter.inputs(forFlags: [.capsLock]) == [.controlUp])
    // Pressing Caps Lock while Control is held spoils the press.
    #expect(interpreter.inputs(forFlags: [.capsLock, .control]) == [.controlDown])
    #expect(interpreter.inputs(forFlags: [.control]) == [.otherKey])
}

@Test func repeatedIdenticalFlagsAreIgnored() {
    var interpreter = ControlFlagsInterpreter()
    #expect(interpreter.inputs(forFlags: [.control]) == [.controlDown])
    #expect(interpreter.inputs(forFlags: [.control]).isEmpty)
    #expect(interpreter.inputs(forFlags: []) == [.controlUp])
    #expect(interpreter.inputs(forFlags: []).isEmpty)
}

@Test func resetForgetsAControlThatWasDownWhenMonitoringStopped() {
    var interpreter = ControlFlagsInterpreter()
    _ = interpreter.inputs(forFlags: [.control])
    interpreter.reset()
    #expect(interpreter.inputs(forFlags: [.control]) == [.controlDown])
}

// MARK: With the real detector behind it

private func tap(_ feed: inout ControlTapFeed, at time: Double, length: Double = 0.05) -> Bool {
    let down = feed.flagsChanged([.control], at: time)
    let up = feed.flagsChanged([], at: time + length)
    return down || up
}

@Test func twoQuickControlTapsMakeADoubleTap() {
    var feed = ControlTapFeed()
    #expect(tap(&feed, at: 10) == false)
    #expect(tap(&feed, at: 10.2) == true)
}

@Test func aKeyDownBetweenOrDuringTapsBreaksTheDoubleTap() {
    var between = ControlTapFeed()
    #expect(tap(&between, at: 0) == false)
    #expect(between.otherEvent(at: 0.1) == false)          // Control, then "a", then Control
    #expect(tap(&between, at: 0.2) == false)

    var during = ControlTapFeed()
    #expect(tap(&during, at: 0) == false)
    _ = during.flagsChanged([.control], at: 0.2)
    _ = during.otherEvent(at: 0.22)                         // Ctrl+C
    #expect(during.flagsChanged([], at: 0.25) == false)
}

@Test func ctrlShiftThenCleanTapsStillWork() {
    var feed = ControlTapFeed()
    _ = feed.flagsChanged([.control], at: 0)
    _ = feed.flagsChanged([.control, .shift], at: 0.05)
    _ = feed.flagsChanged([], at: 0.1)                      // a combo is not a tap
    // The press must not leak: the next two clean taps are a double tap, the one after a combo is not swallowed.
    #expect(tap(&feed, at: 1.0) == false)
    #expect(tap(&feed, at: 1.2) == true)
}

@Test func aComboBetweenTwoTapsBreaksThem() {
    var feed = ControlTapFeed()
    #expect(tap(&feed, at: 0) == false)
    _ = feed.flagsChanged([.control], at: 0.1)
    _ = feed.flagsChanged([.control, .command], at: 0.12)
    _ = feed.flagsChanged([], at: 0.15)
    #expect(tap(&feed, at: 0.25) == false)
}

@Test func resetDropsAHalfFinishedDoubleTap() {
    var feed = ControlTapFeed()
    #expect(tap(&feed, at: 0) == false)
    feed.reset()
    #expect(tap(&feed, at: 0.2) == false)
}
