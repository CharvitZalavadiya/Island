import Testing
@testable import IslandCore

/// While the voice banner's check step is up, Return and keypad Enter send and Escape cancels; every other key does nothing.
@Test func returnAndEnterSendEscapeCancelsNothingElseDoes() {
    #expect(VoiceKeys.action(forKeyCode: 36) == .send)      // Return
    #expect(VoiceKeys.action(forKeyCode: 76) == .send)      // keypad Enter
    #expect(VoiceKeys.action(forKeyCode: 53) == .cancel)    // Escape
    let others = (UInt16(0)...UInt16(200)).filter { ![36, 76, 53].contains($0) }
    #expect(others.allSatisfy { VoiceKeys.action(forKeyCode: $0) == nil })
}
