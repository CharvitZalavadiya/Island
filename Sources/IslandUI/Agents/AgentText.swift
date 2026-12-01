import Foundation
import IslandCore

/// The words an agent card shows, made safe to put in a row: what Claude Code sends (a command, a question, a session name)
/// can be thousands of characters long, hold line breaks, terminal escape codes or characters that reorder the text around
/// them. Nothing here trusts it: a row shows one short line, cut in the tail, with every control character as a space.
enum AgentText {
    /// The longest line a card shows, in characters (the ellipsis of a cut one counts inside it).
    static let lineLimit = 200
    /// How much of a text is looked at when it has nothing on it yet or its lines are counted (a request can hold a megabyte).
    static let maxScan = 100_000

    /// The first line of `text` that has something on it, at most `limit` characters.
    ///
    /// Line breaks (any of them) end the line; blank lines in front are skipped. A control character (a tab, an escape code)
    /// becomes a space. The characters that make text run the other way or reorder its neighbours (the override, embedding and
    /// isolate marks) become a space too, so a command shows in the order it is written in: a command must never read
    /// differently from what it does. Right-to-left text itself is kept as it is. A line that is cut ends in "…".
    static func firstLine(_ text: String, limit: Int = lineLimit) -> String {
        guard limit > 0 else { return "" }
        // A single "character" can be made of thousands of marks, so the scalars are capped too. A text of any size is never
        // walked whole: the walk stops at the end of the first line with something on it, or at the cap, or after `maxScan`.
        let scalarCap = limit * 4
        var line = String.UnicodeScalarView()
        var kept = 0
        var overflow = false
        var scanned = 0
        for scalar in text.unicodeScalars {
            scanned += 1
            if scanned > Self.maxScan { return "…" }       // all blank so far, and a great deal more: it is not shown as empty
            if isLineBreak(scalar) {
                if hasContent(line) { break }
                if kept > 0 {                                   // a blank line (or one of only invisible marks): start again
                    line = String.UnicodeScalarView()
                    kept = 0
                }
                continue
            }
            if kept < scalarCap {
                line.append(visible(scalar))
                kept += 1
            } else {
                overflow = true                                 // longer than any line shown: no need to look further
                break
            }
        }
        var result = trimmed(String(line))
        if overflow || result.count > limit {
            var head = result.prefix(max(limit - 1, 0))
            while let last = head.last, last.isWhitespace { head = head.dropLast() }
            result = String(head) + "…"
        }
        return result
    }

    /// How many more lines with something on them follow the first one (a row shows only the first, and says there is more).
    static func extraLineCount(in text: String) -> Int {
        var count = 0
        var lineHasContent = false
        for scalar in text.unicodeScalars.prefix(maxScan) {
            if isLineBreak(scalar) {
                if lineHasContent { count += 1 }
                lineHasContent = false
            } else if showsSomething(scalar) {
                lineHasContent = true
            }
        }
        if lineHasContent { count += 1 }
        return max(count - 1, 0)
    }

    /// A longer look at `text` for a tooltip: line breaks kept, the same characters as spaces, at most `limit` characters.
    static func tooltip(_ text: String, limit: Int = 1_000) -> String {
        guard limit > 0 else { return "" }
        var result = String.UnicodeScalarView()
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars.prefix(limit * 4) {
            defer { previous = scalar }
            if previous == "\r", scalar == "\n" { continue }              // "\r\n" is one line break
            result.append(isLineBreak(scalar) ? "\n" : visible(scalar))
        }
        let whole = trimmed(String(result))
        guard whole.count > limit || text.unicodeScalars.count > limit * 4 else { return whole }
        return String(whole.prefix(max(limit - 1, 0))) + "…"
    }

    /// How long ago, for a row: "just now", "2 min ago", "3 h ago", "2 d ago".
    static func age(since date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        guard seconds >= 60 else { return "just now" }          // also a clock that went back
        guard seconds >= 3_600 else { return "\(Int(seconds / 60)) min ago" }
        guard seconds >= 86_400 else { return "\(Int(seconds / 3_600)) h ago" }
        return "\(Int(seconds / 86_400)) d ago"
    }

    /// The folder a session runs in: the last part of its path, as one short line ("/" for the top folder, "" for no path).
    static func folderName(of cwd: String) -> String {
        let parts = cwd.split(separator: "/", omittingEmptySubsequences: true)
        let name = parts.last.map(String.init) ?? (cwd.hasPrefix("/") ? "/" : "")
        return firstLine(name, limit: 60)
    }

    /// The small count on the Agents tab: nothing for none, the number up to 9, then "9+".
    static func badgeText(pending: Int) -> String? {
        guard pending > 0 else { return nil }
        return pending > 9 ? "9+" : String(pending)
    }

    // MARK: Characters

    static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value < 0x80 { return (0x0A...0x0D).contains(scalar.value) }      // the common case, without a table look-up
        return CharacterSet.newlines.contains(scalar)
    }

    /// The scalar as it is shown: a space for a control character and for the marks that reorder text around them.
    static func visible(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        if scalar.value < 0x80 { return scalar.value < 0x20 || scalar.value == 0x7F ? " " : scalar }
        if scalar.properties.generalCategory == .control || isBidiControl(scalar) { return " " }
        return scalar
    }

    /// The embedding, override and isolate marks (U+202A to U+202E, U+2066 to U+2069). The plain left-to-right and
    /// right-to-left marks only steer the characters next to them and are left alone.
    static func isBidiControl(_ scalar: Unicode.Scalar) -> Bool {
        (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
    }

    /// Whether a scalar puts anything on the line: not a space, a control character or an invisible mark (a zero-width one).
    static func showsSomething(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value < 0x80 { return (0x21...0x7E).contains(scalar.value) }
        let category = scalar.properties.generalCategory
        return !scalar.properties.isWhitespace && category != .control && category != .format
    }

    private static func hasContent(_ line: String.UnicodeScalarView) -> Bool {
        line.contains(where: showsSomething)
    }

    private static func trimmed(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
              let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return "" }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: scalars[first...last])
        return String(result)
    }
}


/// A permission request's command as a card draws it, in the banner and in the Agents tab alike. ONLY the drawing: the command
/// Claude Code runs is never touched.
///
/// The person approves what will actually run, so nothing may hide in the drawing: control characters and the marks that
/// reorder text become spaces (as in `AgentText`), and every run of three or more blank lines becomes ONE marker line with the
/// real count ("⋮ 80 blank lines ⋮"), so padding can never push the rest out of view. A line is blank only when every character
/// on it is White_Space or a control character (shown as a space): a line with anything else on it, even only an invisible
/// format character (a zero-width space, a direction mark), is a line of the command, drawn and counted, never collapsed.
/// The result is cut at `AgentLimits.commandDisplayLimit` Unicode SCALARS, never in the middle of a Character, with a "…".
/// A command longer than that cannot be allowed from Island (`AgentCardOffer`). `wasCut` and `hiddenScalars` come from this one
/// cut: there is no second count that could tell a different story. The view draws `breakableText` (zero-width breaks in long
/// runs, so nothing is clipped at the side); everything here is worked out from `text`.
struct AgentCommandDisplay: Equatable {
    /// A run of this many blank lines, or more, is drawn as one marker line.
    static let blankRunToCollapse = 3

    /// What is drawn: one line per line of the command, blank runs as markers, at most the limit in scalars ("…" included).
    let text: String
    /// Whether anything was left out (the drawing ends in "…").
    let wasCut: Bool
    /// How many scalars of the drawing (after the changes above) were left out; 0 when nothing was. An approximation of how
    /// much of the command is not shown (a marker stands for its blank lines).
    let hiddenScalars: Int

    init(_ command: String, limit: Int = AgentLimits.commandDisplayLimit) {
        // One pass over the command. At most limit + 1 scalars of the drawing are kept (enough to know where to cut, and that
        // there is more); the rest is only counted. A line is held back only while it is blank so far.
        var drawn = String.UnicodeScalarView()
        var total = 0
        func put(_ scalar: Unicode.Scalar) {
            if total <= limit { drawn.append(scalar) }
            total += 1
        }
        var linesPut = 0
        func startLine() {
            if linesPut > 0 { put("\n") }
            linesPut += 1
        }
        var blankRun = 0
        func putBlankRun() {
            if blankRun >= Self.blankRunToCollapse {
                startLine()
                for scalar in "⋮ \(blankRun) blank lines ⋮".unicodeScalars { put(scalar) }
            } else {
                for _ in 0..<blankRun { startLine() }                 // one or two: kept, as empty lines
            }
            blankRun = 0
        }
        var lineHasContent = false
        var held = String.UnicodeScalarView()                         // the spaces in front of a line's first visible character
        var heldCount = 0
        var previous: Unicode.Scalar?
        for scalar in command.unicodeScalars {
            defer { previous = scalar }
            if AgentText.isLineBreak(scalar) {
                if previous == "\r", scalar == "\n" { continue }    // "\r\n" is one line break
                if !lineHasContent { blankRun += 1 }
                lineHasContent = false
                held = String.UnicodeScalarView()
                heldCount = 0
                continue
            }
            let shown = AgentText.visible(scalar)
            if lineHasContent {
                put(shown)
            } else if Self.isContent(scalar) {
                putBlankRun()
                startLine()
                for space in held { put(space) }
                total += heldCount - held.count                       // spaces held beyond what is kept are counted all the same
                held = String.UnicodeScalarView()
                heldCount = 0
                lineHasContent = true
                put(shown)
            } else {
                if held.count <= limit { held.append(shown) }
                heldCount += 1
            }
        }
        // Blank lines at the end (a run never followed by a visible line) hide nothing: they are not drawn.

        guard total > limit else {
            text = String(drawn)
            wasCut = false
            hiddenScalars = 0
            return
        }
        // Cut before the first Character that would not fit with the "…", whole Characters only.
        var kept = String.UnicodeScalarView()
        var keptCount = 0
        for character in String(drawn) {
            let size = character.unicodeScalars.count
            if keptCount + size > limit - 1 { break }
            kept.append(contentsOf: character.unicodeScalars)
            keptCount += size
        }
        kept.append("…")
        text = String(kept)
        wasCut = true
        hiddenScalars = total - keptCount
    }

    /// Whether a scalar makes its line a line of content: anything but White_Space and control characters (which are shown as
    /// spaces). Format and invisible characters count: a line of them is never collapsed.
    static func isContent(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value < 0x80 { return scalar.value > 0x20 && scalar.value != 0x7F }
        return !scalar.properties.isWhitespace && scalar.properties.generalCategory != .control
    }

    // MARK: Wrapping

    /// A run of this many Characters with no space in it is followed by a zero-width space in the drawing (`breakable`).
    static let breakRun = 16

    /// `text` as `Text` is given it: the same, with a zero-width space (U+200B) after every 16th Character of a run that has no
    /// space in it, so that SwiftUI can always wrap it. ONLY the drawing: `text`, `wasCut`, `hiddenScalars` and the command
    /// Claude Code runs are untouched.
    ///
    /// Why: SwiftUI breaks a word that is longer than the line, but not every one. Letters glued with a combining grapheme
    /// joiner ("x" + U+034F, two hundred times) stay on ONE line and are clipped at the box's edge, and the box's height and its
    /// "Scroll for N more lines" cue are measured downwards only, so neither would say a thing. With a break after every 16
    /// Characters such a run wraps onto lines of its own like any text, the drawn height grows, and the cue counts those lines.
    ///
    /// The breaks go between Characters (grapheme clusters), so a Character is never split (a family emoji stays one), and
    /// they are zero-width: what shows is exactly the same scalars, only wrapped. A run ends at a space that lets a line break
    /// there (White_Space, not a no-break space, and nothing else in its Character): a word of up to 16 Characters is
    /// unchanged. A no-break space, or a space with a mark on it, offers no break, so it counts as part of the run.
    static func breakable(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var run = 0
        for character in text {
            if offersLineBreak(character) {
                run = 0
            } else {
                if run == breakRun {
                    result.append("\u{200B}")
                    run = 0
                }
                run += 1
            }
            result.append(contentsOf: character.unicodeScalars)
        }
        return String(result)
    }

    /// The drawing as `Text` is given it (`breakable`).
    var breakableText: String { Self.breakable(text) }

    /// Whether a line may break at this Character: every scalar in it is a space that lets a line break there (White_Space, not
    /// one of the no-break spaces U+00A0, U+2007, U+202F).
    static func offersLineBreak(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { scalar in
            scalar.properties.isWhitespace && scalar.value != 0x00A0 && scalar.value != 0x2007 && scalar.value != 0x202F
        }
    }
}
