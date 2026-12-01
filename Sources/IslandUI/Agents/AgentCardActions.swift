import SwiftUI
import IslandCore

/// Which buttons a card offers, worked out apart from the view so it can be tested without clicking anything.
///
/// A permission request gets Allow and Deny, unless its command is too long to be shown whole (`AgentCommandDisplay` cut it):
/// then it gets no Allow, only Deny and a word saying why (the rest is decided in the terminal). The person must be able to read
/// what they approve, and a command that is cut cannot be read here. A question never gets Allow or Deny (Allow would let it run
/// with no answer): a question Island can answer (one part, pick one) gets one button per option, and any other question gets no
/// button at all, only a word saying to answer it in the terminal. A finished turn needs nothing from the person.
struct AgentCardOffer: Equatable {
    var allow = false
    var deny = false
    /// The answers of a question Island can answer, one button each; empty otherwise.
    var options: [String] = []
    /// Shown instead of option buttons when the card is a question Island cannot answer.
    var note: String?
    /// Shown where Allow would be, when Allow is not offered because the command is too long to review here.
    var allowNote: String?
    /// The note in place of Allow for a command too long to review here.
    static let tooLongNote = "Too long to review here. Deny it, or decide in the terminal."

    /// The most option buttons shown (Claude Code asks for two to four; this only guards against a message that sends hundreds).
    static let maxOptions = 8
    static let terminalNote = "Answer this one in the terminal."

    init(_ card: AgentCard) {
        switch card.kind {
        case .permission:
            deny = true
            if AgentCommandDisplay(card.detail).wasCut {
                allowNote = Self.tooLongNote
            } else {
                allow = true
            }
        case .question:
            if card.answerable {
                options = Array(card.options.prefix(Self.maxOptions))
            } else {
                note = Self.terminalNote
            }
        case .finished:
            break
        }
    }

    /// Nothing to show at all (a finished card).
    var isEmpty: Bool { !allow && !deny && options.isEmpty && note == nil && allowNote == nil }
}

/// The buttons under an agent card, in the Agents tab and (later) in the notch banner.
///
/// ALLOW IS A DELIBERATE CLICK. Nothing here is the default button: no Return, no keyboard shortcut, no initial focus. The
/// only way to allow a request is to press Allow with the pointer (a test reads this file and the tab's and fails if any of
/// those words come back).
struct AgentCardActions: View {
    let card: AgentCard
    /// Allow, Deny and the options only go through while the gate is open, and shut it behind them. Whoever shows these buttons
    /// shuts the gate too when the buttons may have moved (`shutsGate`), and gives every card of a list the same gate.
    let gate: AnswerGate
    var onAllow: () -> Void
    var onDeny: () -> Void
    var onAnswer: (String) -> Void
    /// How many characters of an option its button shows (the tab's 30; the narrower notch banner passes fewer).
    var optionLimit = AgentCardActions.optionTitleLimit
    /// The widest an option's button may be, its text cut in the tail to fit; nil (the tab) for as wide as its text. The banner
    /// sets it so a row always holds three, whatever the characters (wide letters, CJK, emoji).
    var optionMaxWidth: CGFloat?
    /// The width the note that stands where Allow would be wraps at (the banner, two short lines); nil for one line (the tab).
    var allowNoteWidth: CGFloat?

    /// An option's button text in the tab: one short line (the whole option is in its tooltip).
    static let optionTitleLimit = 30

    /// A click that answers goes through while the gate is open, and shuts it; one inside the gate is ignored, silently.
    private func answer(_ send: () -> Void) {
        if gate.take() { send() }
    }

    var body: some View {
        let offer = AgentCardOffer(card)
        if !offer.isEmpty {
            WrappingRow(spacing: 6, lineSpacing: 6) {
                // None of these takes keyboard focus (as the tab bar's buttons do not): Tab and Space never reach Allow, and no focus ring
                // lands on whichever button comes first.
                if offer.allow {
                    PillButton(title: "Allow", prominent: true, tint: IslandTheme.agents) { answer(onAllow) }.focusable(false)
                } else if let allowNote = offer.allowNote {
                    allowNoteView(allowNote)
                }
                if offer.deny { PillButton(title: "Deny") { answer(onDeny) }.focusable(false) }
                ForEach(Array(offer.options.enumerated()), id: \.offset) { _, option in
                    optionButton(AgentText.firstLine(option, limit: optionLimit)) { answer { onAnswer(option) } }
                        .focusable(false)
                        .help(AgentText.tooltip(option, limit: 300))
                }
                if let note = offer.note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(height: 24)
                }
            }
            .clipped()
        }
    }

    /// The words where Allow would be: one line, or (with `allowNoteWidth`) two short ones, never taller than a button.
    @ViewBuilder
    private func allowNoteView(_ note: String) -> some View {
        let text = Text(note)
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.7))
        if let allowNoteWidth {
            text
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.leading)
                .frame(width: allowNoteWidth, height: 24, alignment: .leading)
        } else {
            text
                .lineLimit(1)
                .fixedSize()
                .frame(height: 24)
        }
    }

    /// An option's button: the plain pill, or (with `optionMaxWidth`) the same pill that is never wider than that, its text cut.
    @ViewBuilder
    private func optionButton(_ title: String, action: @escaping () -> Void) -> some View {
        if let optionMaxWidth {
            Button(action: action) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .frame(maxWidth: optionMaxWidth)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(Color.white.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.white)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        } else {
            PillButton(title: title, action: action)
        }
    }
}

/// Puts its views in a row and starts a new row when the next one does not fit the width it is given.
struct WrappingRow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(in: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged = arrange(in: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, arranged.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(in width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {              // does not fit: the next row
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), frames)
    }
}
