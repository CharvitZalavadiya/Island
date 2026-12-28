import SwiftUI
import IslandCore

/// The voice banner: what the island shows from the double-tap on Control until the result has been read. It draws
/// `IslandModel.voice` and nothing else; `VoiceController` moves it on.
///
/// - Listening: a moving waveform on the left, the newest words as they are heard, and an X that drops everything.
/// - The check step: the words, "Send in 3", Cancel and Send.
/// - Working, done, failed: the steps (a spinner, a green tick or a red cross each) and the result line.
///
/// THE WORDS ARE UNTRUSTED. The transcript, and everything made from it (a step's "Opening <name>", "Opened <name>"), is drawn
/// only through `oneLine` (built on `AgentText`'s character rules: line breaks, control characters and the marks that reorder
/// text become spaces, and it is cut to a set number of characters), each text has its own line limit, and every part of the
/// banner has a set size and is clipped to it. So no transcript, however long or odd, makes the banner taller or wider than
/// `NotchGeometry.voiceBannerSize(for:)`, moves its buttons or draws over them.
///
/// SEND AND CANCEL ARE FOR THE POINTER. No button is the default one, none has a key, none takes keyboard focus (a test reads
/// this file). Return and Esc are the panel's, during the check step only (`IslandPanelController` takes the keyboard for that
/// step and gives it back after). A click on Send is ignored for a moment after the check step appears (`AnswerGate`), so a click
/// aimed at the listening banner never sends; Cancel always works, as nothing runs from it.
struct VoiceBanner: View {
    let card: VoiceCard
    let onSend: () -> Void
    let onCancel: () -> Void
    /// Shut when the banner appears and whenever its phase changes; only Send goes through it.
    @State private var sendGate: AnswerGate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `now` is the Send gate's clock (tests move it by hand).
    init(card: VoiceCard, onSend: @escaping () -> Void, onCancel: @escaping () -> Void, now: @escaping () -> Date = Date.init) {
        self.card = card
        self.onSend = onSend
        self.onCancel = onCancel
        _sendGate = State(initialValue: AnswerGate(now: now))
    }

    // The closed island's layout, shared with the tests that click it.
    static let closedTopGap: CGFloat = 4
    static let closedBottomGap: CGFloat = 8
    /// The island's padding plus its shape's ears (as the agent banner's).
    static let closedSideInset: CGFloat = 20 + NotchShape.expanded.top
    /// The notch the banner's height is laid out for (as the agent banner's tests use): a lower one leaves room spare.
    static let referenceTopInset: CGFloat = 38
    static let waveformWidth: CGFloat = 30
    static let closeSize: CGFloat = 18
    /// A step's row, and the space under it.
    static let rowHeight: CGFloat = 18
    static let rowSpacing: CGFloat = 4
    static let buttonRowHeight: CGFloat = 26
    /// Characters shown of the transcript: its end while listening (one line), its start in the check step (two lines).
    static let liveLimit = 120
    static let checkLimit = 240
    static let titleLimit = 80
    static let messageLimit = 300
    /// The most steps listed; a longer list shows its newest (where a failure is).
    static let maxShownSteps = 6

    /// How wide the banner's content is: the island's frame for this card, less the island's padding on each side.
    static func contentWidth(for card: VoiceCard) -> CGFloat {
        NotchGeometry.voiceBannerSize(for: card).width - 2 * closedSideInset
    }

    /// How tall the banner's content is: the island's frame for this card, less the notch and the gaps above and below.
    static func contentHeight(for card: VoiceCard) -> CGFloat {
        max(NotchGeometry.voiceBannerSize(for: card).height - referenceTopInset - closedTopGap - closedBottomGap, 0)
    }

    /// "Send in 3", for the check step's countdown.
    static func countdownText(_ secondsLeft: Int?) -> String {
        secondsLeft.map { "Send in \(max($0, 0))" } ?? "Ready to send"
    }

    var body: some View {
        content
            .frame(width: Self.contentWidth(for: card), height: Self.contentHeight(for: card), alignment: .topLeading)
            .clipped()
            .foregroundStyle(.white)
            .shutsGate(sendGate, whenChanging: card.phase)
    }

    @ViewBuilder
    private var content: some View {
        switch card.phase {
        case .listening: listening
        case .confirming: checking
        case .working, .done, .failed: progress
        }
    }

    // MARK: Listening

    private var listening: some View {
        let words = Self.oneLine(card.transcript, limit: Self.liveLimit, fromEnd: true)
        return HStack(alignment: .center, spacing: 10) {
            VoiceWaveform(animated: !reduceMotion)
                .frame(width: Self.waveformWidth, height: 26)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Listening")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    closeButton
                }
                .frame(height: Self.closeSize)
                // The newest words: the start is what gets cut.
                Text(words.isEmpty ? "Speak now…" : words)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(words.isEmpty ? 0.45 : 0.95))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// The X while listening: drops what was heard; nothing has run.
    private var closeButton: some View {
        Button(action: onCancel) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: Self.closeSize, height: Self.closeSize)
                .background(Color.white.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel("Stop listening and drop what was heard")
        .help("Stop listening (nothing is run)")
    }

    // MARK: The check step

    private var checking: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(AgentCommandDisplay.breakable(Self.oneLine(card.transcript, limit: Self.checkLimit)))
                .font(.system(size: 13, weight: .medium))
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .clipped()
                .help(AgentText.tooltip(card.transcript))
            Spacer(minLength: 4)
            // Always at the foot of the banner, whatever the words: the buttons never move.
            HStack(spacing: 8) {
                Text(Self.countdownText(card.secondsLeft))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(IslandTheme.accent)
                    .lineLimit(1)
                    .fixedSize()
                Text("Return sends, Esc cancels")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                PillButton(title: "Cancel", action: onCancel)
                    .focusable(false)
                    .accessibilityLabel("Cancel the command; nothing is run")
                    .help("Cancel (nothing is run)")
                PillButton(title: "Send", prominent: true, tint: IslandTheme.accent) {
                    if sendGate.take() { onSend() }
                }
                .focusable(false)
                .accessibilityLabel("Send the command now")
                .help("Send it now")
            }
            .frame(height: Self.buttonRowHeight)
        }
    }

    // MARK: Working, done, failed

    @ViewBuilder
    private var progress: some View {
        let steps = Array(card.steps.suffix(Self.maxShownSteps))
        if steps.isEmpty {
            // A failure before any step (nothing heard, a permission refused): its mark beside the message.
            HStack(alignment: .top, spacing: 8) {
                stateIcon(phaseState)
                messageText(lines: 3)
            }
        } else {
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                    stepRow(step)
                }
                messageText(lines: 2)
            }
        }
    }

    private var phaseState: VoiceStep.State {
        switch card.phase {
        case .done: .done
        case .failed: .failed
        case .listening, .confirming, .working: .running
        }
    }

    private func stepRow(_ step: VoiceStep) -> some View {
        let title = AgentText.firstLine(step.title, limit: Self.titleLimit)
        return HStack(spacing: 8) {
            stateIcon(step.state)
            Text(title)
                .font(.system(size: 12, weight: step.state == .running ? .semibold : .regular))
                .foregroundStyle(.white.opacity(step.state == .running ? 1 : 0.8))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(height: Self.rowHeight)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(Self.stateWord(step.state))")
    }

    @ViewBuilder
    private func stateIcon(_ state: VoiceStep.State) -> some View {
        switch state {
        case .running:
            VoiceSpinner(animated: !reduceMotion).frame(width: 14, height: 14)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(IslandTheme.tasks)
                .frame(width: 14, height: 14)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(IslandTheme.danger)
                .frame(width: 14, height: 14)
        }
    }

    private static func stateWord(_ state: VoiceStep.State) -> String {
        switch state {
        case .running: "in progress"
        case .done: "done"
        case .failed: "failed"
        }
    }

    @ViewBuilder
    private func messageText(lines: Int) -> some View {
        if let message = card.message {
            Text(AgentCommandDisplay.breakable(Self.oneLine(message, limit: Self.messageLimit)))
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(lines)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
                .help(AgentText.tooltip(message, limit: 600))
        }
    }

    // MARK: Safe text

    /// `text` as one line: every line break, control character and reordering mark is a space (`AgentText.visible`), a run of
    /// spaces is one, and at most `limit` characters are kept, from the start or (`fromEnd`) from the end, with "…" where it was
    /// cut. Every line is kept, not only the first (`AgentText.firstLine`): the check step must show all that will be sent, as far
    /// as it fits. At most `limit * 4` scalars are read from that end, so a text of any size is never walked whole.
    static func oneLine(_ text: String, limit: Int, fromEnd: Bool = false) -> String {
        guard limit > 0 else { return "" }
        let cap = limit * 4
        let scalars = text.unicodeScalars
        let window = fromEnd ? Array(scalars.suffix(cap)) : Array(scalars.prefix(cap))
        let readAll = fromEnd ? scalars.dropLast(cap).isEmpty : scalars.dropFirst(cap).isEmpty
        var flat = String.UnicodeScalarView()
        var lastWasSpace = true                                       // also drops the spaces in front
        for scalar in window {
            let shown = AgentText.isLineBreak(scalar) ? " " : AgentText.visible(scalar)
            let isSpace = shown.properties.isWhitespace
            if isSpace, lastWasSpace { continue }
            flat.append(isSpace ? " " : shown)
            lastWasSpace = isSpace
        }
        let line = String(flat).trimmingCharacters(in: .whitespaces)
        guard !readAll || line.count > limit else { return line }
        if fromEnd {
            return "…" + String(line.suffix(limit - 1)).trimmingCharacters(in: .whitespaces)
        }
        return String(line.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: Where the banner sits

    /// Inside the closed island, whose frame is `NotchGeometry.voiceBannerSize(for:)`: under the notch, within the padding of
    /// the island's black shape. A click away from the buttons does nothing.
    func inClosedIsland(topInset: CGFloat) -> some View {
        padding(.top, topInset + Self.closedTopGap)
            .padding(.horizontal, Self.closedSideInset)
            .padding(.bottom, Self.closedBottomGap)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
    }

    /// Over the top of the open island (or the focus card), as a card of its own like the agent banner's. A click on the card
    /// away from its buttons does nothing, and does not reach the tab under it either.
    func inOpenIsland(topPadding: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        return padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(shape.fill(Color(white: 0.13)))
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
            .contentShape(shape)
            .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
            .padding(.top, topPadding)
    }

    // MARK: Wired to the controller

    /// The island's voice banner for `card`: Send and Cancel go to the controller, which ignores a Send outside the check step.
    @MainActor
    static func wired(card: VoiceCard, voice: VoiceController, now: @escaping () -> Date = Date.init) -> VoiceBanner {
        VoiceBanner(card: card, onSend: { voice.send() }, onCancel: { voice.cancel() }, now: now)
    }
}

/// The listening mark: five bars that rise and fall while the microphone is on. It is not the sound level (the listener reports
/// none); it says "listening", not "how loud". Not animated (Reduce Motion), the bars stand still. Redrawn at most 20 times a
/// second, and only while it shows.
struct VoiceWaveform: View {
    let animated: Bool

    static let barCount = 5
    static let barWidth: CGFloat = 3.5

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !animated)) { context in
            let levels = Self.levels(at: context.date.timeIntervalSinceReferenceDate, animated: animated)
            GeometryReader { geometry in
                HStack(alignment: .center, spacing: (geometry.size.width - CGFloat(Self.barCount) * Self.barWidth) / CGFloat(Self.barCount - 1)) {
                    ForEach(0..<Self.barCount, id: \.self) { index in
                        Capsule()
                            .fill(IslandTheme.accent)
                            .frame(width: Self.barWidth, height: max(geometry.size.height * levels[index], Self.barWidth))
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Listening")
    }

    /// Each bar's height, as a part of the waveform's height (above 0, at most 1). Still, a fixed shape; animated, a wave that
    /// runs along the bars.
    static func levels(at time: TimeInterval, animated: Bool) -> [CGFloat] {
        guard animated else { return [0.35, 0.65, 1, 0.65, 0.35] }
        return (0..<barCount).map { index in
            let wave = sin(time * 7 + Double(index) * 0.9)
            return CGFloat(0.3 + 0.7 * (wave + 1) / 2)
        }
    }
}

/// A step that is running: an arc that turns (or, not animated, stands still).
private struct VoiceSpinner: View {
    let animated: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !animated)) { context in
            let turns = animated ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) : 0
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(turns * 360))
                .padding(1)
        }
    }
}
