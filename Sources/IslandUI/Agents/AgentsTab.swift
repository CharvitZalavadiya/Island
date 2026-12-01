import SwiftUI
import Observation
import IslandCore

/// One card as a row of the Agents tab shows it: short, one-line text only (see `AgentText`).
struct AgentCardSummary: Equatable {
    /// The session's name, one line.
    var name: String
    /// The last part of the session's folder, and the whole path for its tooltip.
    var folder: String
    var folderPath: String
    var age: String
    /// The tool a permission request is about ("Bash"), nil for the other kinds.
    var tool: String?
    /// What a permission request would run, exactly as the banner shows it (`AgentCommandDisplay`, drawn by `AgentCommandBox`);
    /// nil for the other kinds.
    var command: AgentCommandDisplay?
    /// A question's first line; empty for the other kinds.
    var text: String
    /// The other parts of a question, one line each, that the row does not show.
    var extraLines: Int
    /// A question's longer look, for the tooltip; empty for the other kinds.
    var fullText: String

    init(_ card: AgentCard, now: Date) {
        name = AgentText.firstLine(card.label, limit: SessionLabel.maxCharacters)
        folder = AgentText.folderName(of: card.session.cwd)
        folderPath = AgentText.tooltip(card.session.cwd, limit: 400)
        age = AgentText.age(since: card.createdAt, now: now)
        tool = nil
        command = nil
        text = ""
        extraLines = 0
        fullText = ""
        switch card.kind {
        case .permission:
            let prefix = "wants to use "
            let tool = AgentText.firstLine(card.title.hasPrefix(prefix) ? String(card.title.dropFirst(prefix.count)) : card.title, limit: 24)
            self.tool = tool.isEmpty ? nil : tool
            command = AgentCommandDisplay(card.detail)                   // the whole command, in a box that scrolls
        case .question:
            text = AgentText.firstLine(card.detail)
            extraLines = AgentText.extraLineCount(in: card.detail)         // a question with several parts: one line each
            fullText = AgentText.tooltip(card.detail)
        case .finished:
            break
        }
    }
}

/// The Connect / Disconnect clicks of the Agents tab, with their rule: Connect writes to Claude Code's settings only after TWO
/// clicks, the first showing exactly what will be added and the second saying yes to it. `confirm()` does nothing unless the
/// preview was shown first, and nothing here is ever called by the tab appearing.
@MainActor
@Observable
final class AgentConnectModel {
    @ObservationIgnored private let controller: AgentsController
    /// Shut for `AnswerGate.seconds` after a preview or a question opens: the second click of a double-click, which lands on the
    /// button that has just taken the place of the first, is ignored, so nothing is written before it could have been read.
    @ObservationIgnored private let gate: AnswerGate
    /// The preview is showing, and the next click on "Add to Claude Code" writes.
    private(set) var isPreviewing = false
    private(set) var preview = ""
    /// "Remove from Claude Code?" is showing, and the next click on Remove takes Island's hooks out.
    private(set) var isConfirmingDisconnect = false
    /// Why the last Connect or Disconnect changed nothing, in words.
    private(set) var error: String?

    init(controller: AgentsController, clock: @escaping () -> Date = Date.init) {
        self.controller = controller
        gate = AnswerGate(now: clock)
    }

    /// Connect can only be tried while Agents can run at all (with no socket, hooks would only make every request fall back).
    var canConnect: Bool {
        if case .unavailable = controller.connection { return false }
        return true
    }

    /// The first click: show what Connect (or Repair) would add. Writes nothing.
    func showPreview() {
        guard canConnect else { return }
        error = nil
        isConfirmingDisconnect = false
        preview = controller.preview()
        isPreviewing = true
        gate.shut()
    }

    /// Closes the preview or the question without doing anything.
    func cancel() {
        isPreviewing = false
        isConfirmingDisconnect = false
        error = nil
    }

    /// The second click: add the hooks. Only after the preview, and not inside the gate.
    func confirm() {
        guard isPreviewing, gate.take() else { return }
        do {
            try controller.connect()
            isPreviewing = false
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The first click on Disconnect: ask. Removes nothing.
    func askToDisconnect() {
        error = nil
        isPreviewing = false
        isConfirmingDisconnect = true
        gate.shut()
    }

    /// The second click: take Island's hooks out. Only after the question, and not inside the gate.
    func confirmDisconnect() {
        guard isConfirmingDisconnect, gate.take() else { return }
        isConfirmingDisconnect = false
        do {
            try controller.disconnect()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The Agents tab: what Claude Code is waiting for (newest first, with the buttons that answer it), what finished lately, and
/// how Island is connected to Claude Code. A long list scrolls; nothing here grows past the tab.
struct AgentsTab: View {
    let controller: AgentsController
    /// Tests pin the clock; the island lets the ages tick on (every 30 seconds).
    var now: Date?
    /// The clock the click gate reads (tests move it by hand).
    var clock: () -> Date

    init(controller: AgentsController, now: Date? = nil, clock: @escaping () -> Date = Date.init) {
        self.controller = controller
        self.now = now
        self.clock = clock
    }

    var body: some View {
        if let now {
            AgentsTabBody(controller: controller, now: now, clock: clock)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                AgentsTabBody(controller: controller, now: context.date, clock: clock)
            }
        }
    }
}

private struct AgentsTabBody: View {
    let controller: AgentsController
    let now: Date
    @State private var connect: AgentConnectModel
    @State private var gate: AnswerGate

    init(controller: AgentsController, now: Date, clock: @escaping () -> Date) {
        self.controller = controller
        self.now = now
        _connect = State(initialValue: AgentConnectModel(controller: controller, clock: clock))
        _gate = State(initialValue: AnswerGate(now: clock))
    }

    /// The waiting requests, newest first.
    private var waiting: [AgentCard] { Array(controller.pending.reversed()) }

    /// Everything that decides where the buttons are: when any of it changes, the gate shuts (a click aimed at the layout of a
    /// moment ago must not land on something else: a request arriving above, one going, the connection card or a preview
    /// opening, an error line appearing).
    private struct ButtonLayout: Equatable {
        var waiting: [String]
        var finished: [String]
        var connection: AgentConnectionState
        var isPreviewing: Bool
        var isConfirmingDisconnect: Bool
        var error: String?
    }

    private var layout: ButtonLayout {
        ButtonLayout(waiting: waiting.map(\.id), finished: controller.recent.map(\.id), connection: controller.connection,
               isPreviewing: connect.isPreviewing, isConfirmingDisconnect: connect.isConfirmingDisconnect, error: connect.error)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AgentsHeader(connection: controller.connection, flow: connect)
            if let error = connect.error {
                Text(error)
                    .font(.system(size: 10.5))
                    .foregroundStyle(IslandTheme.danger)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if controller.connection != .connected {
                        AgentConnectionCard(connection: controller.connection, flow: connect)
                    }
                    if !waiting.isEmpty {
                        sectionTitle("Waiting for you", count: waiting.count)
                        ForEach(waiting) { card in
                            AgentPendingRow(card: card, summary: AgentCardSummary(card, now: now), controller: controller, gate: gate)
                        }
                    }
                    if !controller.recent.isEmpty {
                        sectionTitle("Recently finished", count: nil)
                            .padding(.top, waiting.isEmpty ? 0 : 4)
                        ForEach(controller.recent) { card in
                            AgentRecentRow(card: card, summary: AgentCardSummary(card, now: now)) { controller.openSession(card.id) }
                        }
                    }
                    if waiting.isEmpty, controller.recent.isEmpty {
                        AgentsEmptyState(isConnected: controller.connection == .connected)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .shutsGate(gate, whenChanging: layout)
        // The settings file is only read (never written) when the tab opens, so a change made by hand is noticed.
        .onAppear { controller.refreshConnection() }
    }

    private func sectionTitle(_ title: String, count: Int?) -> some View {
        Text(count.map { "\(title) · \($0)" } ?? title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.white.opacity(0.5))
            .lineLimit(1)
    }
}

// MARK: Header and connection

private struct AgentsHeader: View {
    let connection: AgentConnectionState
    let flow: AgentConnectModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(IslandTheme.agents)
            Text("Agents").font(.system(size: 12, weight: .semibold))
            Circle().fill(dot).frame(width: 6, height: 6)
            Text(summary).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            Spacer(minLength: 8)
            if connection == .connected {
                if flow.isConfirmingDisconnect {
                    // The question is where the link was, with Cancel at the very end: a double-click on the link cancels.
                    Text("Remove from Claude Code?").font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    PillButton(title: "Remove", prominent: true, tint: IslandTheme.danger, height: 22) { flow.confirmDisconnect() }
                        .focusable(false)
                    PillButton(title: "Cancel", height: 22) { flow.cancel() }
                        .focusable(false)
                } else {
                    Button { flow.askToDisconnect() } label: {
                        Text("Disconnect").font(.system(size: 10.5)).underline().foregroundStyle(.white.opacity(0.5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help("Take Island's hooks out of Claude Code's settings again (it asks first)")
                }
            }
        }
        .frame(height: 22)
    }

    private var summary: String {
        switch connection {
        case .connected: "Connected"
        case .notConnected: "Not connected"
        case .needsRepair: "Needs repair"
        case .unavailable: "Unavailable"
        }
    }

    private var dot: Color {
        switch connection {
        case .connected: IslandTheme.tasks
        case .notConnected: .white.opacity(0.35)
        case .needsRepair: IslandTheme.keepAwake
        case .unavailable: IslandTheme.danger
        }
    }
}

/// How to connect: what Connect does, its button, and after a first click exactly what it would add and a second button that
/// adds it. A problem shows its reason and the same flow as Repair, or (when Agents cannot run at all) a button that is off.
struct AgentConnectionCard: View {
    let connection: AgentConnectionState
    let flow: AgentConnectModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.message(for: connection))
                .font(.system(size: 11.5))
                .foregroundStyle(isUnavailable ? IslandTheme.danger : .white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            if flow.isPreviewing, canConnect {
                HStack(spacing: 8) {
                    PillButton(title: "Add to Claude Code", prominent: true, tint: IslandTheme.agents) { flow.confirm() }
                        .focusable(false)
                    PillButton(title: "Cancel") { flow.cancel() }
                        .focusable(false)
                }
                Text(flow.preview)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                PillButton(title: buttonTitle, prominent: true, tint: IslandTheme.agents) { flow.showPreview() }
                    .focusable(false)
                    .disabled(!canConnect)
                    .opacity(canConnect ? 1 : 0.4)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    private var isUnavailable: Bool {
        if case .unavailable = connection { return true }
        return false
    }

    private var canConnect: Bool { !isUnavailable }

    private var buttonTitle: String {
        if case .needsRepair = connection { return "Repair" }
        return "Connect Claude Code"
    }

    /// What the card says: how Connect works, or the reason of a problem (cut to a few lines).
    static func message(for connection: AgentConnectionState) -> String {
        switch connection {
        case .needsRepair(let reason), .unavailable(let reason):
            AgentText.tooltip(reason, limit: 300)
        case .notConnected, .connected:
            "Connect Claude Code to see here what it is waiting for, and to answer it from the notch. You will see exactly what is added before anything is written."
        }
    }
}

private struct AgentsEmptyState: View {
    let isConnected: Bool

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: "sparkles").font(.system(size: 20)).foregroundStyle(IslandTheme.agents.opacity(0.6))
            Text("Nothing is waiting for you").font(.system(size: 12, weight: .semibold))
            Text(isConnected
                 ? "When Claude Code needs a yes, or asks you something, it shows up here."
                 : "Once it is connected, what Claude Code waits for shows up here.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }
}

// MARK: Rows

/// A request that waits: who asked, where, how long ago, what for, and the buttons that answer it.
private struct AgentPendingRow: View {
    let card: AgentCard
    let summary: AgentCardSummary
    let controller: AgentsController
    let gate: AnswerGate

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            AgentRowTitle(summary: summary, leading: nil)
            what
            AgentCardActions(
                card: card,
                gate: gate,
                onAllow: { controller.allow(card.id) },
                onDeny: { controller.deny(card.id) },
                onAnswer: { option in controller.answer(card.id, option: option) })
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .clipped()
    }

    @ViewBuilder
    private var what: some View {
        switch card.kind {
        case .permission:
            // The same box as the banner's (the tool above it): the whole command, up to six lines tall, scrolling, and saying
            // under it how much more there is.
            if let command = summary.command {
                AgentCommandBox(display: command, tool: summary.tool, toolHelp: AgentText.firstLine(card.title, limit: 200),
                                toolPlacement: .above, lines: 6, fixedHeight: false)
                    .id(card.id)                // its own measured height, never another card's (the row is keyed by card too)
            }
        case .question:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                AgentChip(text: "Question")
                Text(summary.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                AgentMoreLines(count: summary.extraLines)
            }
            .help(summary.fullText)
        case .finished:
            EmptyView()
        }
    }
}

/// A turn that finished: the session, with a green tick. Clicking it brings the session's app forward.
private struct AgentRecentRow: View {
    let card: AgentCard
    let summary: AgentCardSummary
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            AgentRowTitle(summary: summary, leading: "checkmark.circle.fill")
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(card.session.appBundleID == nil ? summary.name : "Open \(summary.name) in its terminal")
    }
}

/// The top line of a row: the session's name (cut in the tail), then its folder and how long ago.
private struct AgentRowTitle: View {
    let summary: AgentCardSummary
    /// An SF Symbol shown in green in front of the name (a finished turn's tick).
    let leading: String?

    var body: some View {
        HStack(spacing: 8) {
            if let leading {
                Image(systemName: leading).font(.system(size: 12)).foregroundStyle(IslandTheme.tasks)
            }
            Text(summary.name)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            if !summary.folder.isEmpty {
                HStack(spacing: 3) {
                    Image(systemName: "folder").font(.system(size: 9))
                    Text(summary.folder).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.55))
                .frame(maxWidth: 140, alignment: .trailing)
                .help(summary.folderPath)
                .layoutPriority(1)
            }
            Text(summary.age)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(2)
        }
    }
}

/// "+2 more lines": what the row does not show of a command or a question (the tooltip and the terminal have it all).
private struct AgentMoreLines: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text(count == 1 ? "+1 more line" : "+\(count) more lines")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .fixedSize()
        }
    }
}

private struct AgentChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(IslandTheme.agents)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(IslandTheme.agents.opacity(0.18), in: Capsule())
    }
}
