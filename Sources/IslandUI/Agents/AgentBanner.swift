import AppKit
import SwiftUI
import IslandCore

/// What the agent banner says, made safe to draw (see `AgentText`): one line of the session's name, the folder, the tool, the
/// command as every card shows it (`AgentCommandDisplay`), the question, and the count of requests waiting.
struct AgentBannerSummary: Equatable {
    /// The session's name, one line (the folder's name when the session has none that shows anything).
    var name: String
    /// The last part of the session's folder, and the whole path for its tooltip.
    var folder: String
    var folderPath: String
    /// The tool a permission request is about ("Bash"), nil for the other kinds.
    var tool: String?
    /// What a permission request would run, as the banner and the tab both show it; nil for the other kinds.
    var display: AgentCommandDisplay?
    /// A question's text (its parts on lines of their own), made safe the same way; empty for the other kinds.
    var question: String
    /// "<name> finished".
    var finishedTitle: String
    /// "+2 waiting" while requests wait (on a finished banner too: never to be read as more finished turns), nil otherwise.
    var moreText: String?

    init(_ card: AgentCard, more: Int) {
        let folder = AgentText.folderName(of: card.session.cwd)
        let label = AgentText.firstLine(card.label, limit: SessionLabel.maxCharacters)
        name = label.isEmpty ? (folder.isEmpty ? "Claude Code" : folder) : label
        self.folder = folder
        folderPath = AgentText.tooltip(card.session.cwd, limit: 400)
        finishedTitle = "\(name) finished"
        moreText = more > 0 ? "+\(more) waiting" : nil
        tool = nil
        display = nil
        question = ""
        switch card.kind {
        case .permission:
            let prefix = "wants to use "
            let named = card.title.hasPrefix(prefix) ? String(card.title.dropFirst(prefix.count)) : card.title
            let tool = AgentText.firstLine(named, limit: AgentBanner.toolLimit)
            self.tool = tool.isEmpty ? nil : tool
            display = AgentCommandDisplay(card.detail)
        case .question:
            question = AgentText.tooltip(card.detail, limit: AgentBanner.questionLimit)
        case .finished:
            break
        }
    }
}

/// Where a banner sits (the closed island, or over the open island), and the one click that belongs to the whole banner: a
/// finished turn's, which goes to its session. It goes there once per banner, so the second click of a double click does nothing
/// more (and the controller puts the banner away at the first).
private struct AgentBannerPlacement: View {
    enum Place {
        case closedIsland(topInset: CGFloat)
        case openIsland(topPadding: CGFloat)
    }

    let banner: AgentBanner
    let place: Place
    /// The finished card whose session a click has already gone to.
    @State private var openedCardID: String?

    var body: some View {
        switch place {
        case .closedIsland(let topInset):
            clickable(
                banner
                    .padding(.top, topInset + AgentBanner.closedTopGap)
                    .padding(.horizontal, AgentBanner.closedSideInset)
                    .padding(.bottom, AgentBanner.closedBottomGap)
                    // As big as the island, so a finished banner's click works anywhere on it (its size is still its own).
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top),
                shape: Rectangle())
        case .openIsland(let topPadding):
            let shape = RoundedRectangle(cornerRadius: 16)
            clickable(
                banner
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(shape.fill(Color(white: 0.13)))
                    .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1)),
                shape: shape)
                .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
                .padding(.top, topPadding)
        }
    }

    /// `content` with its click: the session for a finished turn whose app is known, nothing for any other banner.
    @ViewBuilder
    private func clickable<Content: View, S: Shape>(_ content: Content, shape: S) -> some View {
        if banner.opensSessionOnClick {
            content
                .contentShape(shape)
                .onTapGesture { openSessionOnce() }
                .help("Open \(AgentText.firstLine(banner.card.label, limit: 60)) in its terminal")
        } else {
            content.contentShape(shape)
        }
    }

    private func openSessionOnce() {
        guard openedCardID != banner.card.id else { return }
        openedCardID = banner.card.id
        banner.onOpen()
    }
}

/// The banner that drops from the notch when an agent asks for something: who asks (the session's name and folder), what for (the
/// command, or the question), and the buttons that answer it. A turn that finished gets a short one with a green tick.
///
/// ALLOW IS A DELIBERATE CLICK ON WHAT IS DRAWN. The buttons are `AgentCardActions`, so they answer only through `gate`, which
/// shuts behind every answer and whenever the banner appears or its card changes: a click aimed at the banner of a moment ago
/// never answers the one that has just taken its place. No button is the default one, none has a key, none takes keyboard
/// focus (a test reads this file). A click on the banner itself, away from its buttons, does nothing at all; only the small X
/// puts it away, and the request then still waits in the Agents tab.
///
/// Nothing in it ever grows past the island's frame (`NotchGeometry.agentBannerSize(for:)`): every line is one line, cut in
/// the tail; the command's box (`AgentCommandBox`) is always four lines tall, scrolls with its scroller shown, and says under it
/// how much more there is; a question shows at most two lines. A command too long to show whole cannot be allowed here.
struct AgentBanner: View {
    let card: AgentCard
    /// How many requests wait besides this banner's own (shown as "+2 waiting").
    let more: Int
    let gate: AnswerGate
    var onAllow: () -> Void
    var onDeny: () -> Void
    var onAnswer: (String) -> Void
    /// A click on a finished banner whose app is known (`opensSessionOnClick`): the session's terminal comes forward. No button
    /// calls it.
    var onOpen: () -> Void
    /// The X: the banner goes, the request stays (`AgentsController.dismissBanner`).
    var onDismiss: () -> Void
    /// What the command's box shows, whenever it changes (`AgentCommandBox.onLayout`; tests read it, the island does not).
    var onCommandLayout: ((AgentCommandBox.Layout) -> Void)? = nil

    static let questionLimit = 400
    static let toolLimit = 18
    /// The command's box is this many lines tall, whatever the command (so the buttons are always in the same place).
    static let commandLines = 4
    /// An option's button text: fewer characters than the tab's, and never wider than a third of the banner's row.
    static let optionTitleLimit = 18
    static let optionMaxWidth: CGFloat = 110
    /// The most option buttons the banner shows (Claude Code asks with two to four). A question with more is answered in the
    /// Agents tab or the terminal, never from a banner showing only some of its options.
    static let maxOptions = 4

    // The closed island's layout, shared with the tests that click it.
    static let closedTopGap: CGFloat = 4
    static let closedBottomGap: CGFloat = 8
    /// The island's padding plus its shape's ears.
    static let closedSideInset: CGFloat = 20 + NotchShape.expanded.top
    static let headerHeight: CGFloat = 18
    static let closeSize: CGFloat = 18
    /// The coloured bar and the space after it.
    static let barColumn: CGFloat = 4 + 10
    /// The width the note in place of Allow wraps at: two short lines beside Deny.
    static let allowNoteWidth: CGFloat = 162

    /// How wide the banner's content is: the island's frame for this card, less the island's padding on each side.
    static func contentWidth(for card: AgentCard) -> CGFloat {
        NotchGeometry.agentBannerSize(for: card).width - 2 * closedSideInset
    }

    /// Whatever decides where the buttons are: when it changes the gate shuts.
    private struct GateKey: Equatable {
        var id: String
        var more: Int
        var kind: AgentCardKind
    }

    var body: some View {
        let words = AgentBannerSummary(card, more: more)
        HStack(alignment: .top, spacing: 10) {
            Capsule()
                .fill(Self.sessionColour(for: card.session.sessionID))
                .frame(width: 4)
                .frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 6) {
                header(words)
                switch card.kind {
                case .permission:
                    if let display = words.display {
                        AgentCommandBox(display: display, tool: words.tool, toolHelp: AgentText.firstLine(card.title, limit: 200),
                                        toolPlacement: .beside, lines: Self.commandLines, fixedHeight: true,
                                        width: Self.contentWidth(for: card) - Self.barColumn, onLayout: onCommandLayout)
                            // A box of its own for each card: a new request never starts with the last one's measured height.
                            .id(card.id)
                    }
                    actions
                case .question:
                    Text(words.question)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(AgentText.tooltip(card.detail))
                    actions
                case .finished:
                    EmptyView()
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: Self.contentWidth(for: card), alignment: .topLeading)
        .foregroundStyle(.white)
        .shutsGate(gate, whenChanging: GateKey(id: card.id, more: more, kind: card.kind))
    }

    // MARK: Parts

    /// The session's name and folder (or, for a finished turn, the tick and "<name> finished"), the count of other requests
    /// and the X, on one line of a set height.
    private func header(_ words: AgentBannerSummary) -> some View {
        HStack(spacing: 6) {
            if card.kind == .finished {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(IslandTheme.tasks)
                Text(words.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("finished")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .fixedSize()
            } else {
                Text(words.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !words.folder.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "folder").font(.system(size: 9))
                        Text(words.folder).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: 120, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(words.folderPath)
                    .layoutPriority(1)
                }
            }
            Spacer(minLength: 6)
            if let moreText = words.moreText {
                Text(moreText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .fixedSize()
                    .help(more == 1 ? "1 request is waiting in the Agents tab" : "\(more) requests are waiting in the Agents tab")
                    .layoutPriority(2)
            }
            closeButton
                .layoutPriority(2)
        }
        .frame(height: Self.headerHeight)
        // Marks stacked high above or below a letter (hundreds can follow one) never draw over the notch or the command.
        .clipped()
    }

    /// The small X: puts the banner away. It answers nothing, so it is not held back by the gate.
    private var closeButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: Self.closeSize, height: Self.closeSize)
                .background(Color.white.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel("Put this banner away")
        .help(card.kind == .finished ? "Put this banner away" : "Put this banner away (the request still waits in the Agents tab)")
    }

    /// The buttons that answer (with no Allow, and a note in its place, for a command too long to show whole).
    private var actions: some View {
        AgentCardActions(card: shownCard, gate: gate, onAllow: onAllow, onDeny: onDeny, onAnswer: onAnswer,
                         optionLimit: Self.optionTitleLimit, optionMaxWidth: Self.optionMaxWidth, allowNoteWidth: Self.allowNoteWidth)
    }

    /// The card as the buttons are drawn for it: a question with more options than the banner shows is offered to the terminal
    /// (and the Agents tab), never as a few of its options.
    private var shownCard: AgentCard {
        guard card.kind == .question, card.answerable, card.options.count > Self.maxOptions else { return card }
        var shown = card
        shown.answerable = false
        return shown
    }

    // MARK: Where the banner sits

    /// Inside the closed island, whose frame is `NotchGeometry.agentBannerSize(for:)`: under the notch, within the padding of
    /// the island's black shape.
    func inClosedIsland(topInset: CGFloat) -> some View {
        AgentBannerPlacement(banner: self, place: .closedIsland(topInset: topInset))
    }

    /// Over the top of the open island (or the focus card), as a card of its own like the calendar alert's. A click on the card
    /// away from its buttons does nothing, and does not reach the tab under it either.
    func inOpenIsland(topPadding: CGFloat) -> some View {
        AgentBannerPlacement(banner: self, place: .openIsland(topPadding: topPadding))
    }

    /// A finished turn whose app is known goes to its session on a click anywhere on the banner (it answers nothing). Every other
    /// banner does nothing on a click away from its buttons.
    var opensSessionOnClick: Bool { card.kind == .finished && card.session.appBundleID != nil }

    // MARK: Colour

    /// The colours a session's bar can have (no green: green is a finished turn's tick).
    private static let sessionColours: [Color] = [
        IslandTheme.agents, IslandTheme.accent, IslandTheme.keepAwake, IslandTheme.focus,
        IslandTheme.link, IslandTheme.swatch, IslandTheme.tools, IslandTheme.danger,
    ]

    /// The colour of a session's bar: always the same for the same session (in every run, unlike `hashValue`), so the banners of
    /// several sessions are told apart at a glance.
    static func sessionColour(for sessionID: String) -> Color {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325                    // FNV-1a
        for byte in sessionID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return sessionColours[Int(hash % UInt64(sessionColours.count))]
    }

    // MARK: Wired to the controller

    /// The island's banner for `card`: each button answers THIS card through the controller (a card that has gone in the
    /// meantime gets nothing: the controller sends nothing for it), a click on a finished banner goes to its session, and the X
    /// puts the banner away only while it still shows this card, so an X clicked a moment late never puts away the next
    /// request's banner unseen.
    @MainActor
    static func wired(card: AgentCard, more: Int, gate: AnswerGate, agents: AgentsController, model: IslandModel) -> AgentBanner {
        let id = card.id
        return AgentBanner(
            card: card, more: more, gate: gate,
            onAllow: { agents.allow(id) },
            onDeny: { agents.deny(id) },
            onAnswer: { option in agents.answer(id, option: option) },
            onOpen: { agents.openSession(id) },
            onDismiss: { if model.agentBanner?.id == id { agents.dismissBanner() } })
    }
}
