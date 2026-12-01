import AppKit
import CoreText
import SwiftUI
import IslandCore

/// A permission request's command as the banner and the Agents tab both draw it (`AgentCommandDisplay`): the tool's tag, the
/// command in a monospaced box that wraps and scrolls (scroller shown where the system allows), and under the box, always
/// visible, how much more there is: "Scroll for 12 more lines" when the command is taller than the box, and "+16,401 more
/// characters" when it was cut (a cut command cannot be allowed from Island, see `AgentCardOffer`). Nothing is ever clipped at
/// the side: the text is drawn with a zero-width break in every long run (`AgentCommandDisplay.breakable`), so every line wraps
/// inside the box and anything that does not fit is below it, where the cue counts it.
///
/// HOW THE LINES ARE COUNTED. The truth is what SwiftUI really draws: the text inside the box reports its drawn height (a
/// preference read back into state), and a one-line sample in the same font reports the real line height. The box is exactly
/// `lines` of those lines tall (the tab's: as tall as the drawn text, up to `lines`), and the cue counts the drawn lines below
/// it. Until the first measurement arrives (a layout pass after the box first appears) a model is used: CoreText at the width
/// the caller gives, or the command's own lines. That one-pass lag is safe: the buttons that answer are held back by the click
/// gate for 0.7 s after a banner or a list appears, and an ordinary command measures the same as its model, so nothing visibly
/// changes. Once measured, the measurement alone decides, both ways: CoreText lets a run of spaces hang at the end of a line
/// where SwiftUI wraps it onto lines of its own (the model would count too few: 2 lines for 7 drawn), and it cannot break a
/// run of no-break spaces where SwiftUI does (the model would count too many: 7 for 3 drawn, a cue with nothing below).
struct AgentCommandBox: View {
    /// Where the tool's tag sits: in front of the box (the banner, where height is short) or above it (the tab).
    enum ToolPlacement {
        case beside, above
    }

    let display: AgentCommandDisplay
    var tool: String?
    /// The tag's tooltip (the tool's whole name).
    var toolHelp: String?
    var toolPlacement: ToolPlacement = .above
    /// How many lines the box shows.
    let lines: Int
    /// true: always `lines` tall, and the line under it always kept (the banner: its buttons never move); false: as tall as the
    /// command, up to `lines`, and the line under it only when there is something to say (the tab, which scrolls as a whole).
    let fixedHeight: Bool
    /// The width this whole piece (tag included) is drawn at, when the caller knows it (the banner): the model's estimate before
    /// the first measurement. nil (the tab): until then the command's own lines are counted, without wrapping.
    var width: CGFloat?
    /// Called with what the box shows whenever it changes (tests read the measured height and the cue through it).
    var onLayout: ((Layout) -> Void)?

    /// The command's text as drawn inside the box: its height and the width it wraps at.
    @State private var drawn: CGSize?
    /// One line of the box's font, as drawn.
    @State private var drawnLineHeight: CGFloat?

    // MARK: Sizes

    static let fontSize: CGFloat = 11
    static var font: Font { .system(size: fontSize, design: .monospaced) }
    private static var nsFont: NSFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }
    /// The line height before the first measurement: the font's ascender and descender each rounded up to whole points, plus its
    /// leading, which is how SwiftUI lays this font's lines out (14 points for 11-point SF Mono; a test checks it against the
    /// measurement, so an ordinary command does not move when the measurement arrives).
    static let fallbackLineHeight: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        return ceil(font.ascender) + ceil(-font.descender) + font.leading
    }()
    static let verticalPadding: CGFloat = 2
    static let leadingPadding: CGFloat = 6
    /// Room on the right so an overlay scroller never sits on the text.
    static let trailingPadding: CGFloat = 12
    /// The line under the box.
    static let infoHeight: CGFloat = 13
    static let spacing: CGFloat = 3
    static let tagSpacing: CGFloat = 6

    /// The piece's width in the banner: the banner's content less its coloured bar.
    static let bannerWidth: CGFloat = NotchGeometry.agentBannerSize(for: .permission).width - 2 * AgentBanner.closedSideInset - AgentBanner.barColumn

    /// What the model says, without measuring anything: the command's lines as CoreText wraps them in a box `width` wide.
    struct Measure: Equatable {
        /// The command's lines as they wrap in the box.
        var visualLines: Int
        /// How many lines tall the box is.
        var shownLines: Int
        /// The lines below the box.
        var overflow: Int
    }

    /// The model. `width` is the box's own width (without the tag); the text inside it is narrower by its padding and (as if it
    /// were always there) the scroller.
    static func measure(_ display: AgentCommandDisplay, lines: Int, fixedHeight: Bool, width: CGFloat) -> Measure {
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let visual = visualLineCount(display.breakableText, width: width - leadingPadding - trailingPadding - scroller)
        let shown = fixedHeight ? lines : min(max(visual, 1), lines)
        return Measure(visualLines: visual, shownLines: shown, overflow: max(visual - shown, 0))
    }

    /// What the box shows: the line height, its height in lines and points, and the cue's number (0: no cue).
    struct Layout: Equatable {
        var lineHeight: CGFloat
        var shownLines: Int
        var boxHeight: CGFloat
        var overflow: Int
        /// The drawn text's height, nil until it was measured.
        var drawnHeight: CGFloat?
    }

    /// The box's layout: from the measurement once there is one, from the model before. `estimateWidth` is the box's own width,
    /// for the model before the first measurement (nil: the command's own lines, without wrapping).
    static func layout(_ display: AgentCommandDisplay, lines: Int, fixedHeight: Bool, estimateWidth: CGFloat?, drawn: CGSize?,
                       drawnLineHeight: CGFloat?) -> Layout {
        let lineHeight = drawnLineHeight ?? fallbackLineHeight
        let modelLines: Int
        if let estimateWidth {
            modelLines = measure(display, lines: lines, fixedHeight: fixedHeight, width: estimateWidth).visualLines
        } else {
            modelLines = display.text.split(separator: "\n", omittingEmptySubsequences: false).count
        }
        let drawnLines = drawn.map { max(Int(($0.height / lineHeight - 0.02).rounded(.up)), 1) }
        let shown = fixedHeight ? lines : min(max(drawnLines ?? modelLines, 1), lines)
        let textHeight = CGFloat(shown) * lineHeight
        let overflow: Int
        if let drawn {
            // Anything drawn below the box, in whole drawn lines.
            overflow = drawn.height > textHeight + 0.5 ? max(Int(((drawn.height - textHeight) / lineHeight - 0.02).rounded(.up)), 1) : 0
        } else {
            overflow = max(modelLines - shown, 0)
        }
        return Layout(lineHeight: lineHeight, shownLines: shown, boxHeight: textHeight + 2 * verticalPadding, overflow: overflow,
                      drawnHeight: drawn?.height)
    }

    /// How many lines `text` takes in the box's font when CoreText wraps it at `width` points (at least 1).
    static func visualLineCount(_ text: String, width: CGFloat) -> Int {
        guard !text.isEmpty, width > 0 else { return 1 }
        let setter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: nsFont]))
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 10_000_000), transform: nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
        return max((CTFrameGetLines(frame) as? [CTLine])?.count ?? 1, 1)
    }

    static func cue(overflow: Int) -> String {
        overflow == 1 ? "Scroll for 1 more line" : "Scroll for \(overflow.formatted()) more lines"
    }

    /// The tag's width as it is drawn (its text and its padding).
    static func tagWidth(_ tool: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        return ceil(NSAttributedString(string: tool, attributes: [.font: font]).size().width) + 13
    }

    // MARK: The view

    var body: some View {
        let tagBeside = toolPlacement == .beside ? tool : nil
        let estimate = width.map { $0 - (tagBeside.map { Self.tagWidth($0) + Self.tagSpacing } ?? 0) }
        let layout = Self.layout(display, lines: lines, fixedHeight: fixedHeight, estimateWidth: estimate, drawn: drawn,
                                 drawnLineHeight: drawnLineHeight)
        VStack(alignment: .leading, spacing: Self.spacing) {
            if toolPlacement == .above, let tool { tag(tool) }
            HStack(alignment: .top, spacing: Self.tagSpacing) {
                if let tagBeside { tag(tagBeside).padding(.top, Self.verticalPadding) }
                box(height: layout.boxHeight)
            }
            if fixedHeight || layout.overflow > 0 || display.wasCut {
                info(overflow: layout.overflow)
            }
        }
        .background(lineSample)
        .onPreferenceChange(DrawnTextSize.self) { size in
            if let size, size != drawn { drawn = size }
        }
        .onPreferenceChange(DrawnLineHeight.self) { height in
            if let height, height > 0, height != drawnLineHeight { drawnLineHeight = height }
        }
        .onAppear { onLayout?(layout) }
        .onChange(of: layout) { _, new in onLayout?(new) }
    }

    private func tag(_ tool: String) -> some View {
        Text(tool)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(IslandTheme.agents)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(IslandTheme.agents.opacity(0.18), in: Capsule())
            .help(toolHelp ?? tool)
    }

    private func box(height: CGFloat) -> some View {
        ScrollView(.vertical) {
            // With a zero-width break in every long run (`AgentCommandDisplay.breakable`), so no line is ever wider than the box:
            // the box clips nothing sideways, and whatever does not fit is drawn below, where the cue counts it.
            Text(display.breakableText)
                .font(Self.font)
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                // What SwiftUI really drew: the truth the cue and the tab's box height are worked out from.
                .background(GeometryReader { proxy in Color.clear.preference(key: DrawnTextSize.self, value: proxy.size) })
                .padding(.leading, Self.leadingPadding)
                .padding(.trailing, Self.trailingPadding)
                .padding(.vertical, Self.verticalPadding)
        }
        .scrollIndicators(.visible)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    /// One line in the box's font, never shown: its drawn height is the line height the box is counted in.
    private var lineSample: some View {
        Text("Mg")
            .font(Self.font)
            .fixedSize()
            .hidden()
            .background(GeometryReader { proxy in Color.clear.preference(key: DrawnLineHeight.self, value: proxy.size.height) })
            .allowsHitTesting(false)
    }

    /// Under the box: the scroll cue on the left, what was cut on the right.
    private func info(overflow: Int) -> some View {
        HStack(spacing: 6) {
            if overflow > 0 {
                Text(Self.cue(overflow: overflow))
                    .help("The box scrolls: the rest of the command is below")
            }
            Spacer(minLength: 4)
            if display.wasCut {
                Text("+\(display.hiddenScalars.formatted()) more characters")
                    .help("About \(display.hiddenScalars.formatted()) more characters (counted in Unicode scalars) are not shown here; the terminal has the whole command")
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(.white.opacity(0.6))
        .lineLimit(1)
        .frame(height: Self.infoHeight)
    }
}

/// The drawn size of a command box's text (the last one reported in a box's subtree).
private struct DrawnTextSize: PreferenceKey {
    static let defaultValue: CGSize? = nil
    static func reduce(value: inout CGSize?, nextValue: () -> CGSize?) {
        if let next = nextValue() { value = next }
    }
}

/// The drawn height of one line of a command box's font.
private struct DrawnLineHeight: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}
