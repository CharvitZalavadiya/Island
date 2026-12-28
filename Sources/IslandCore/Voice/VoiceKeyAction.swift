/// What a key does while the voice banner is in its check step (the 3 s before the command runs).
public enum VoiceKeyAction: Equatable, Sendable {
    /// Run the command now.
    case send
    /// Drop it; nothing has run.
    case cancel
}

public enum VoiceKeys {
    /// Return (36) and the keypad's Enter (76) send, Escape (53) cancels, and every other key is none of Island's business
    /// (it goes on to the app the person is in).
    public static func action(forKeyCode keyCode: UInt16) -> VoiceKeyAction? {
        switch keyCode {
        case 36, 76: .send
        case 53: .cancel
        default: nil
        }
    }
}
