import Testing
@testable import IslandCore

/// Feeds a quick tap (Control down at `time`, up `length` later) and returns whether it completed a double tap.
private func tap(_ detector: inout ControlTapDetector, at time: Double, length: Double = 0.05) -> Bool {
    _ = detector.handle(.controlDown, at: time)
    return detector.handle(.controlUp, at: time + length)
}

@Test func twoQuickTapsMakeADoubleTap() {
    var detector = ControlTapDetector()
    #expect(tap(&detector, at: 0) == false)
    #expect(tap(&detector, at: 0.2) == true)
}

@Test func aSingleTapDoesNothing() {
    var detector = ControlTapDetector()
    #expect(detector.handle(.controlDown, at: 0) == false)
    #expect(detector.handle(.controlUp, at: 0.05) == false)
}

@Test func aSlowSecondTapStartsOverInsteadOfCounting() {
    var detector = ControlTapDetector()
    #expect(tap(&detector, at: 0) == false)
    #expect(tap(&detector, at: 1.0) == false)      // too late to pair with the first: it is a new first tap
    #expect(tap(&detector, at: 1.2) == true)       // ...and pairs with the one after it
}

@Test func holdingControlLongerThanMaxPressIsNotATap() {
    var detector = ControlTapDetector()
    #expect(detector.handle(.controlDown, at: 0) == false)
    #expect(detector.handle(.controlUp, at: 0.5) == false)
    #expect(tap(&detector, at: 0.6) == false)      // still needs two fresh taps
    #expect(tap(&detector, at: 0.8) == true)
}

@Test func anotherKeyBetweenDownAndUpCancelsTheTap() {
    var detector = ControlTapDetector()
    #expect(detector.handle(.controlDown, at: 0) == false)
    #expect(detector.handle(.otherKey, at: 0.02) == false)   // Ctrl+C
    #expect(detector.handle(.controlUp, at: 0.05) == false)
    #expect(tap(&detector, at: 0.1) == false)                // only a first tap
    #expect(tap(&detector, at: 0.3) == true)
}

@Test func anotherKeyBetweenTapsResetsTheCount() {
    var detector = ControlTapDetector()
    #expect(tap(&detector, at: 0) == false)
    #expect(detector.handle(.otherKey, at: 0.1) == false)
    #expect(tap(&detector, at: 0.2) == false)      // counts as a first tap again
    #expect(tap(&detector, at: 0.4) == true)
}

@Test func threeQuickTapsGiveOneDoubleTapThenStartOver() {
    var detector = ControlTapDetector()
    #expect(tap(&detector, at: 0) == false)
    #expect(tap(&detector, at: 0.2) == true)
    #expect(tap(&detector, at: 0.4) == false)      // the third alone is a first tap
}

@Test func aRepeatedControlDownWithoutUpIsIgnored() {
    var detector = ControlTapDetector()
    #expect(detector.handle(.controlDown, at: 0) == false)
    #expect(detector.handle(.controlDown, at: 0.2) == false)   // key repeat must not restart the press
    #expect(detector.handle(.controlUp, at: 0.4) == false)     // 0.4 s since the first down: held too long, not a tap
                                                               // (had the repeat restarted it, this 0.2 s press would be one)
    #expect(tap(&detector, at: 0.5) == false)                  // so a quick pair still needs two fresh taps
    #expect(tap(&detector, at: 0.7) == true)
}
