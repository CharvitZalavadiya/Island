import SwiftUI

/// A short pause in which a click that answers (Allow, Deny, an option) or confirms a change to Claude Code's settings is
/// ignored. It shuts after any click it let through, and whenever something happens that can move a button from under the
/// pointer (a request arriving or going, the tab appearing, a preview opening). So a double-click, or a click aimed at what was
/// on screen a moment ago, can never land on a different card or on the second step of a change the person has not read.
///
/// The clock is injected so tests move time by hand.
final class AnswerGate {
    /// How long the gate stays shut.
    static let seconds: TimeInterval = 0.7

    private let now: () -> Date
    private var shutAt: Date?

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    /// Whether a click that answers goes through now. A clock that went back never keeps the gate shut.
    var isOpen: Bool {
        guard let shutAt else { return true }
        let elapsed = now().timeIntervalSince(shutAt)
        return elapsed >= Self.seconds || elapsed < 0
    }

    /// Shuts the gate for `AnswerGate.seconds` from now.
    func shut() {
        shutAt = now()
    }

    /// A click that answers: true (and the gate shuts) when the gate is open, false (and nothing changes) when it is shut.
    @discardableResult
    func take() -> Bool {
        guard isOpen else { return false }
        shut()
        return true
    }
}

extension View {
    /// Shuts `gate` when this view appears and whenever `value` changes. `value` is whatever decides where the buttons are: the
    /// ordered ids of the cards, the state of the connection card. Put it on the view that holds the buttons and pass the same
    /// gate to each `AgentCardActions` below, so no click that was aimed at an earlier layout can answer anything.
    func shutsGate<Value: Equatable>(_ gate: AnswerGate, whenChanging value: Value) -> some View {
        onAppear { gate.shut() }
            .onChange(of: value) { gate.shut() }
    }
}
