import AppKit
import Foundation
import SwiftUI
import Testing
import IslandCore
@testable import IslandUI

// The voice banner, tried with no microphone, no iTerm and no real timer: it is drawn in a window that is never on screen, at
// the island's real frame under a notch 38 points tall, and clicked with real mouse events. The Send gate reads a clock the test
// moves by hand. What a button does is logged (or, for the wired banner, is what a controller over fakes did).
//
// The rules every test leans on: the spoken words are untrusted and never make the banner taller or wider than
// `NotchGeometry.voiceBannerSize(for:)`, nor move or cover its buttons; Send and Cancel are pointer targets; Return and Esc are
// the panel's, during the check step only; and the voice banner is the one shown when another banner is up too.

// MARK: Fixtures

/// The notch of a 14-inch MacBook Pro: what the closed island leaves free above the banner (as in AgentBannerTests).
private let notchInset: CGFloat = 38

private final class Clock {
    var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    /// Past the Send gate.
    func later() { now = now.addingTimeInterval(AnswerGate.seconds + 0.05) }
}

/// What the buttons did, in order.
private final class TapLog {
    var taps: [String] = []
}

private func voiceCard(_ phase: VoicePhase, transcript: String = "open youtube", steps: [VoiceStep] = [], secondsLeft: Int? = nil,
                       message: String? = nil) -> VoiceCard {
    VoiceCard(phase: phase, transcript: transcript, steps: steps, secondsLeft: secondsLeft, message: message)
}

private func step(_ id: String, _ title: String, _ state: VoiceStep.State) -> VoiceStep {
    VoiceStep(id: id, title: title, state: state)
}

/// A banner whose buttons write to `log`; its Send gate reads `clock` (a real clock when there is none).
private func banner(_ card: VoiceCard, log: TapLog = TapLog(), clock: Clock? = nil) -> VoiceBanner {
    VoiceBanner(card: card, onSend: { log.taps.append("send") }, onCancel: { log.taps.append("cancel") },
                now: clock.map { clock in { clock.now } } ?? Date.init)
}

/// The banner as the closed island draws it: the island's black shape at the banner's real frame, the banner under the notch.
private struct ClosedIsland: View {
    let banner: VoiceBanner

    var body: some View {
        let size = NotchGeometry.voiceBannerSize(for: banner.card)
        ZStack(alignment: .top) {
            NotchShape(topRadius: NotchShape.expanded.top, bottomRadius: NotchShape.expanded.bottom).fill(Color.black)
            banner.inClosedIsland(topInset: notchInset)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
    }
}

/// The banner over the top of the open island (or the focus card). Under it the whole island is one big button that logs
/// "under", standing for the tab bar and the tab the banner covers.
private struct OpenIsland: View {
    let banner: VoiceBanner
    let log: TapLog

    var body: some View {
        Button { log.taps.append("under") } label: {
            Color.black.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: IslandMetrics.expandedSize.width, height: IslandMetrics.expandedSize.height)
        .overlay(alignment: .top) { banner.inOpenIsland(topPadding: notchInset + 6) }
    }
}

/// The content area of the closed island's banner (under the notch, inside the island's padding), in the island's points.
private func contentArea(for card: VoiceCard) -> CGRect {
    let size = NotchGeometry.voiceBannerSize(for: card)
    let top = notchInset + VoiceBanner.closedTopGap
    return CGRect(x: VoiceBanner.closedSideInset, y: top, width: size.width - 2 * VoiceBanner.closedSideInset,
                  height: size.height - top - VoiceBanner.closedBottomGap)
}

/// Where the listening waveform is drawn: the left of the content area. Pictures are compared with it left out, because it
/// moves (two pictures taken a moment apart differ there).
private func waveformArea(for card: VoiceCard) -> CGRect {
    let area = contentArea(for: card)
    return CGRect(x: area.minX - 1, y: area.minY - 1, width: VoiceBanner.waveformWidth + 2, height: area.height + 2)
}

/// The listening banner's X (Cancel): at the end of its first row.
private func listeningCancel(for card: VoiceCard) -> CGRect {
    let area = contentArea(for: card)
    return CGRect(x: area.maxX - VoiceBanner.closeSize, y: area.minY, width: VoiceBanner.closeSize, height: VoiceBanner.closeSize)
}

/// A flat patch of colour in a picture of the view: a button, an icon. Points, top-left origin.
private struct Patch {
    var rect: CGRect
    var red: CGFloat
    var green: CGFloat
    var blue: CGFloat

    var isGrey: Bool { abs(red - green) < 0.02 && abs(green - blue) < 0.02 }
    var level: CGFloat { (red + green + blue) / 3 }
}

// MARK: A screen to look at and click (copied in short from AgentBannerTests, whose helper is private)
//
// Kept cheap: every test here runs on the main actor, and the whole UI suite shares it (other tests wait on it with a 30 s wall
// clock, and fail when the queue in front of them is longer than that). So a picture is drawn once and read many times (until
// the next click), pixels are walked with whole-number bounds, and the drawing tests give the main actor back
// (`await Task.yield()`) at their start and between their parts, so their work goes behind what other tests have waiting.

/// The pixel rows and columns `rect` (points) covers in a picture at `scale`, clamped to the picture.
private func pixelBounds(_ rect: CGRect, scale: CGFloat, width: Int, height: Int) -> (left: Int, right: Int, top: Int, bottom: Int) {
    guard !rect.isNull, !rect.isEmpty else { return (0, 0, 0, 0) }
    return (max(Int((rect.minX * scale).rounded()), 0), min(Int((rect.maxX * scale).rounded()), width),
            max(Int((rect.minY * scale).rounded()), 0), min(Int((rect.maxY * scale).rounded()), height))
}

@MainActor
private final class Screen {
    /// The hosting view: flipped, so its points are top-left, as `Patch` is.
    let view: NSView
    let window: NSWindow
    let scale: CGFloat
    /// The picture last drawn; a click draws a new one.
    private var picture: NSBitmapImageRep?

    init<V: View>(_ content: V, size: CGSize, room: CGSize = .zero) {
        let framed = content
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .frame(width: size.width + room.width, height: size.height + room.height, alignment: .topLeading)
        let host = NSHostingView(rootView: framed.background(Color.black).preferredColorScheme(.dark))
        host.frame = CGRect(origin: .zero, size: CGSize(width: size.width + room.width, height: size.height + room.height))
        view = host
        window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false                         // ARC owns it (closing would release it a second time)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFront(nil)
        scale = max(window.backingScaleFactor, 1)
        settle()
    }

    deinit {
        MainActor.assumeIsolated { window.close() }
    }

    /// Lets the view catch up with layout passes (the run loop is NOT pumped).
    func settle() {
        for _ in 0..<3 {
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            window.displayIfNeeded()
        }
    }

    func snapshot() -> NSBitmapImageRep {
        if let picture { return picture }
        settle()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        picture = rep
        return rep
    }

    /// Every flat patch of colour at least `minWidth` points wide, top to bottom, left to right.
    func patches(minWidth: CGFloat = 8) -> [Patch] {
        let rep = snapshot()
        guard let data = rep.bitmapData else { return [] }
        let width = rep.pixelsWide, height = rep.pixelsHigh, samples = rep.samplesPerPixel, stride = rep.bytesPerRow
        let minRun = Int(minWidth * scale)
        struct Open { var minX: Int; var maxX: Int; var top: Int; var bottom: Int; var r: Int; var g: Int; var b: Int }
        func close(_ r: Int, _ g: Int, _ b: Int, _ r2: Int, _ g2: Int, _ b2: Int) -> Bool { abs(r - r2) < 4 && abs(g - g2) < 4 && abs(b - b2) < 4 }
        var open: [Open] = []
        var done: [Open] = []
        for y in 0..<height {
            let row = data + y * stride
            var runs: [Open] = []
            var start = 0
            var r = Int(row[0]), g = Int(row[1]), b = Int(row[2])
            for x in 1...width {
                var ends = x == width
                if !ends {
                    let p = row + x * samples
                    ends = !close(Int(p[0]), Int(p[1]), Int(p[2]), r, g, b)
                }
                guard ends else { continue }
                if x - start >= minRun, r + g + b > 13 { runs.append(Open(minX: start, maxX: x - 1, top: y, bottom: y, r: r, g: g, b: b)) }
                start = x
                if x < width {
                    let p = row + x * samples
                    r = Int(p[0]); g = Int(p[1]); b = Int(p[2])
                }
            }
            var next: [Open] = []
            var used = Set<Int>()
            for run in runs {
                if let i = open.indices.first(where: { !used.contains($0) && close(open[$0].r, open[$0].g, open[$0].b, run.r, run.g, run.b)
                                                        && run.minX <= open[$0].maxX && run.maxX >= open[$0].minX }) {
                    used.insert(i)
                    var box = open[i]
                    box.minX = min(box.minX, run.minX)
                    box.maxX = max(box.maxX, run.maxX)
                    box.bottom = y
                    next.append(box)
                } else {
                    next.append(run)
                }
            }
            for (i, box) in open.enumerated() where !used.contains(i) { done.append(box) }
            open = next
        }
        done.append(contentsOf: open)
        return done.map {
            Patch(rect: CGRect(x: CGFloat($0.minX) / scale, y: CGFloat($0.top) / scale, width: CGFloat($0.maxX - $0.minX + 1) / scale,
                               height: CGFloat($0.bottom - $0.top + 1) / scale),
                  red: CGFloat($0.r) / 255, green: CGFloat($0.g) / 255, blue: CGFloat($0.b) / 255)
        }.sorted { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }
    }

    /// Whether anything but the black page is drawn outside `rect` (points; `.null` for anywhere at all).
    func hasInk(outside rect: CGRect) -> Bool {
        let rep = snapshot()
        guard let data = rep.bitmapData else { return false }
        let inside = pixelBounds(rect, scale: scale, width: rep.pixelsWide, height: rep.pixelsHigh)
        for y in 0..<rep.pixelsHigh {
            let row = data + y * rep.bytesPerRow
            let skips = y >= inside.top && y < inside.bottom
            for x in 0..<rep.pixelsWide {
                if skips, x >= inside.left, x < inside.right { continue }
                let p = row + x * rep.samplesPerPixel
                if Int(p[0]) + Int(p[1]) + Int(p[2]) > 30 { return true }
            }
        }
        return false
    }

    /// How many pixels inside `rect` are (nearly) `colour`.
    func pixels(of colour: Color, in rect: CGRect) -> Int {
        let rep = snapshot()
        guard let data = rep.bitmapData, let target = NSColor(colour).usingColorSpace(.sRGB) else { return 0 }
        let (r, g, b) = (Int((target.redComponent * 255).rounded()), Int((target.greenComponent * 255).rounded()),
                         Int((target.blueComponent * 255).rounded()))
        var count = 0
        let (top, bottom) = (max(Int(rect.minY * scale), 0), min(Int(rect.maxY * scale), rep.pixelsHigh))
        let (left, right) = (max(Int(rect.minX * scale), 0), min(Int(rect.maxX * scale), rep.pixelsWide))
        guard top < bottom, left < right else { return 0 }
        for y in top..<bottom {
            for x in left..<right {
                let p = data + y * rep.bytesPerRow + x * rep.samplesPerPixel
                if abs(Int(p[0]) - r) < 12, abs(Int(p[1]) - g) < 12, abs(Int(p[2]) - b) < 12 { count += 1 }
            }
        }
        return count
    }

    /// Whether every pixel inside `rect` is the same colour (nothing is drawn there but a background).
    func isFlat(_ rect: CGRect) -> Bool {
        let rep = snapshot()
        guard let data = rep.bitmapData else { return false }
        let (top, bottom) = (max(Int(rect.minY * scale), 0), min(Int(rect.maxY * scale), rep.pixelsHigh))
        let (left, right) = (max(Int(rect.minX * scale), 0), min(Int(rect.maxX * scale), rep.pixelsWide))
        guard top < bottom, left < right else { return false }
        let first = data + top * rep.bytesPerRow + left * rep.samplesPerPixel
        let (r, g, b) = (Int(first[0]), Int(first[1]), Int(first[2]))
        for y in top..<bottom {
            for x in left..<right {
                let p = data + y * rep.bytesPerRow + x * rep.samplesPerPixel
                if abs(Int(p[0]) - r) > 3 || abs(Int(p[1]) - g) > 3 || abs(Int(p[2]) - b) > 3 { return false }
            }
        }
        return true
    }

    /// A real click (mouse down, mouse up) at a point of the view.
    func click(_ point: CGPoint) {
        // One short turn of the run loop first: on macOS 15 a button that has just appeared (a new view identity) only takes clicks
        // after the hosting view has had one, which the layout passes of `settle` do not give it.
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.03))
        // (A hosting view is not flipped on every macOS: say where the point is in the view's own coordinates either way.)
        let own = view.isFlipped ? point : CGPoint(x: point.x, y: view.bounds.height - point.y)
        let location = view.convert(own, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
        settle()
        picture = nil
    }

    func click(_ rect: CGRect) { click(CGPoint(x: rect.midX, y: rect.midY)) }
}

/// Where two pictures of the same size differ (points), leaving out `ignored`; nil when they are the same.
@MainActor
private func changes(_ a: Screen, _ b: Screen, ignoring ignored: CGRect = .null) -> CGRect? {
    let (ra, rb) = (a.snapshot(), b.snapshot())
    guard ra.pixelsWide == rb.pixelsWide, ra.pixelsHigh == rb.pixelsHigh, let da = ra.bitmapData, let db = rb.bitmapData else { return nil }
    let skip = pixelBounds(ignored, scale: a.scale, width: ra.pixelsWide, height: ra.pixelsHigh)
    var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
    for y in 0..<ra.pixelsHigh {
        let skips = y >= skip.top && y < skip.bottom
        for x in 0..<ra.pixelsWide {
            if skips, x >= skip.left, x < skip.right { continue }
            let i = y * ra.bytesPerRow + x * ra.samplesPerPixel
            if abs(Int(da[i]) - Int(db[i])) > 6 || abs(Int(da[i + 1]) - Int(db[i + 1])) > 6 || abs(Int(da[i + 2]) - Int(db[i + 2])) > 6 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
    }
    let scale = a.scale
    return maxX < 0 ? nil : CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale, width: CGFloat(maxX - minX + 1) / scale,
                                   height: CGFloat(maxY - minY + 1) / scale)
}

private extension Array where Element == Patch {
    /// Buttons: a pill of 21 to 30 points high, a colour or a plain pill's grey.
    var buttons: [Patch] {
        filter {
            $0.rect.height >= 21 && $0.rect.height <= 30 && $0.rect.width >= 40 && $0.rect.width < 400
                && (!$0.isGrey || ($0.level > 0.1 && $0.level < 0.3))
        }
    }

    /// Send: the one coloured pill.
    var sendButtons: [Patch] { buttons.filter { !$0.isGrey } }
    /// Cancel: the plain grey pill.
    var cancelButtons: [Patch] { buttons.filter(\.isGrey) }
}

/// The black room drawn around a banner's frame to see whether anything spills out of it: wider than any text spills before it
/// is cut, kept small because every pixel of it is read.
private let overflowRoom = CGSize(width: 120, height: 120)

/// `items[index]`, or a failed expectation (never a crash) when there are fewer.
private func pick<T>(_ items: [T], _ index: Int, sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
    try #require(items.indices.contains(index) ? items[index] : nil, "expected at least \(index + 1), found \(items.count)", sourceLocation: sourceLocation)
}

@MainActor
private func closedScreen(_ card: VoiceCard, log: TapLog = TapLog(), clock: Clock? = nil) -> Screen {
    Screen(ClosedIsland(banner: banner(card, log: log, clock: clock)), size: NotchGeometry.voiceBannerSize(for: card))
}

// MARK: Listening

@Test @MainActor func listeningShowsTheTranscriptAndAWaveform() async throws {
    await Task.yield()                                          // give the shared main actor back first (see the Screen notes)
    let card = voiceCard(.listening, transcript: "open youtube")
    let size = NotchGeometry.voiceBannerSize(for: card)
    #expect(size == CGSize(width: 380, height: 104))
    let screen = closedScreen(card)
    let area = contentArea(for: card)
    let wave = waveformArea(for: card)

    // The waveform: bars of the accent colour at the left of the banner, and only there.
    let accent = screen.pixels(of: IslandTheme.accent, in: wave)
    #expect(CGFloat(accent) > 20 * screen.scale * screen.scale, "the waveform's bars on the left: \(accent) accent pixels at scale \(screen.scale)")
    let rest = CGRect(x: wave.maxX, y: area.minY, width: area.maxX - wave.maxX, height: area.height)
    #expect(screen.pixels(of: IslandTheme.accent, in: rest) * 10 < accent, "the accent colour is the waveform's")

    // The transcript: other words change the banner right of the waveform only, inside the content area.
    let words = try #require(changes(screen, closedScreen(voiceCard(.listening, transcript: "open safari please")), ignoring: wave),
                             "the transcript is drawn")
    #expect(words.minX > wave.maxX && area.insetBy(dx: -1, dy: -1).contains(words), "beside the waveform: \(words)")
    #expect(!words.intersects(listeningCancel(for: card)), "the words never reach the X: \(words)")
    // Before the first word something is still said (it is never an empty banner).
    let hint = try #require(changes(screen, closedScreen(voiceCard(.listening, transcript: "")), ignoring: wave))
    #expect(area.insetBy(dx: -1, dy: -1).contains(hint))

    // While listening there is no Send: only the small X, which cancels.
    #expect(screen.patches().buttons.isEmpty, "no Send while listening: \(screen.patches().buttons.map(\.rect))")
    #expect(!screen.isFlat(listeningCancel(for: card)), "the X is drawn at the end of the first row")

    await Task.yield()
    // The waveform moves, and stands still for Reduce Motion (the banner passes `!accessibilityReduceMotion`).
    let first = VoiceWaveform.levels(at: 0, animated: true)
    #expect(first.count == VoiceWaveform.barCount && first != VoiceWaveform.levels(at: 0.25, animated: true))
    #expect(VoiceWaveform.levels(at: 0, animated: false) == VoiceWaveform.levels(at: 7.3, animated: false))
    for time in stride(from: 0.0, through: 3.0, by: 0.07) {
        #expect(VoiceWaveform.levels(at: time, animated: true).allSatisfy { $0 > 0 && $0 <= 1 }, "every bar shows, none outgrows its box")
    }
    // A still waveform draws the same picture whenever it is drawn.
    let still = Screen(VoiceWaveform(animated: false), size: CGSize(width: VoiceBanner.waveformWidth, height: 26))
    try await Task.sleep(nanoseconds: 120_000_000)                // a moment later (the main actor is free meanwhile)
    let later = Screen(VoiceWaveform(animated: false), size: CGSize(width: VoiceBanner.waveformWidth, height: 26))
    #expect(changes(still, later) == nil, "Reduce Motion: the bars stand still")
    #expect(!still.isFlat(CGRect(x: 0, y: 0, width: VoiceBanner.waveformWidth, height: 26)), "and are still drawn")
}

@Test func theLiveTranscriptShowsItsNewestWordsOnOneSafeLine() {
    // While listening the newest words are what matter: the end of the text, on one line.
    let live = VoiceBanner.oneLine("please open the billing project and then check the open pull requests one by one", limit: 30, fromEnd: true)
    #expect(live.hasPrefix("…") && live.hasSuffix("one by one") && live.count <= 30, "\(live)")
    // The check step shows its start.
    let check = VoiceBanner.oneLine("please open the billing project and then check the open pull requests one by one", limit: 30)
    #expect(check.hasPrefix("please open") && check.hasSuffix("…") && check.count <= 30, "\(check)")
    // Short text is left as it is.
    #expect(VoiceBanner.oneLine("open youtube", limit: 30) == "open youtube" && VoiceBanner.oneLine("open youtube", limit: 30, fromEnd: true) == "open youtube")
    #expect(VoiceBanner.oneLine("", limit: 30) == "" && VoiceBanner.oneLine("   \n\t ", limit: 30) == "")

    // Untrusted text: every line is kept (as one line, never only the first: what is sent must be what is shown), and line
    // breaks, control characters and the marks that reorder text are spaces; right-to-left text and emoji stay.
    let hostile = "open safari\nrm -rf ~\r\n\u{1B}[31m\u{7}\u{202E}evil\u{202C} \u{2067}x\u{2069} שלום 🙂👨‍👩‍👧‍👦"
    for fromEnd in [false, true] {
        let line = VoiceBanner.oneLine(hostile, limit: 200, fromEnd: fromEnd)
        #expect(line.contains("open safari") && line.contains("rm -rf ~") && line.contains("שלום") && line.contains("👨‍👩‍👧‍👦"), "\(line)")
        #expect(!line.unicodeScalars.contains { CharacterSet.newlines.contains($0) || $0.properties.generalCategory == .control
            || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) }, "\(line.debugDescription)")
        #expect(!line.contains("  "), "runs of spaces are one: \(line.debugDescription)")
    }
    // Any size: the result is capped, and a megabyte is not walked whole (a quick answer is the proof).
    let huge = String(repeating: "word ", count: 200_000)
    for fromEnd in [false, true] {
        let line = VoiceBanner.oneLine(huge, limit: 120, fromEnd: fromEnd)
        #expect(line.count <= 120 && line.contains("…"))
    }
    let glued = String(repeating: "x\u{034F}", count: 5_000)
    #expect(VoiceBanner.oneLine(glued, limit: 120).count <= 120 && VoiceBanner.oneLine(glued, limit: 120, fromEnd: true).count <= 120)
}

// MARK: The check step

@Test @MainActor func confirmingShowsSendAndCancelAndTheCountdown() async throws {
    await Task.yield()                                          // give the shared main actor back first (see the Screen notes)
    let card = voiceCard(.confirming, transcript: "open youtube", secondsLeft: 3)
    #expect(NotchGeometry.voiceBannerSize(for: card) == CGSize(width: 440, height: 150))
    #expect(VoiceBanner.countdownText(3) == "Send in 3" && VoiceBanner.countdownText(1) == "Send in 1")
    let screen = closedScreen(card)
    let patches = screen.patches()
    let area = contentArea(for: card)

    // Send (the one coloured pill, last) and Cancel; nothing else that looks like a button.
    #expect(patches.buttons.count == 2, "buttons: \(patches.buttons.map(\.rect))")
    let send = try pick(patches.sendButtons, 0)
    let cancel = try pick(patches.cancelButtons, 0)
    #expect(send.rect.minX > cancel.rect.maxX, "Send comes after Cancel")
    #expect(patches.buttons.allSatisfy { area.contains($0.rect) }, "every button is inside the banner")

    // The words above the buttons.
    let words = try #require(changes(screen, closedScreen(voiceCard(.confirming, transcript: "open safari", secondsLeft: 3))), "the words are drawn")
    #expect(words.maxY < cancel.rect.minY && words.minY >= area.minY - 1, "above the buttons: \(words)")
    // The countdown in the buttons' row, before Cancel.
    let count = try #require(changes(screen, closedScreen(voiceCard(.confirming, transcript: "open youtube", secondsLeft: 2))), "the countdown is drawn")
    #expect(count.minY >= cancel.rect.minY - 4 && count.maxY <= cancel.rect.maxY + 4 && count.maxX < cancel.rect.minX && count.minX >= area.minX - 1,
            "\"Send in 3\" in the row of the buttons, before them: \(count)")
}

@Test @MainActor func aClickOnSendAndOnCancelCallsTheRightClosure() async throws {
    await Task.yield()                                          // give the shared main actor back first (see the Screen notes)
    let card = voiceCard(.confirming, secondsLeft: 3)
    let clock = Clock()
    let log = TapLog()
    let screen = closedScreen(card, log: log, clock: clock)
    let patches = screen.patches()
    let send = try pick(patches.sendButtons, 0).rect
    let cancel = try pick(patches.cancelButtons, 0).rect

    // In the moment the check step appears a click on Send does nothing (it may have been aimed at the listening banner).
    screen.click(send)
    #expect(log.taps.isEmpty, "Send went through the instant the check step appeared")
    clock.later()
    screen.click(send)
    #expect(log.taps == ["send"])
    // Cancel is never held back: nothing runs from it.
    screen.click(cancel)
    #expect(log.taps == ["send", "cancel"])
    let quick = TapLog()
    closedScreen(card, log: quick, clock: Clock()).click(cancel)
    #expect(quick.taps == ["cancel"], "Cancel works at once")

    // A click on the banner away from its buttons does nothing.
    let area = contentArea(for: card)
    for point in [CGPoint(x: area.midX, y: area.minY + 8), CGPoint(x: area.minX + 4, y: send.midY), CGPoint(x: area.midX, y: area.maxY + 4),
                  CGPoint(x: 12, y: area.midY)] {
        clock.later()
        screen.click(point)
    }
    #expect(log.taps == ["send", "cancel"], "\(log.taps)")

    await Task.yield()
    // While listening, the X cancels.
    let listening = voiceCard(.listening, transcript: "open")
    let heard = TapLog()
    closedScreen(listening, log: heard).click(listeningCancel(for: listening))
    #expect(heard.taps == ["cancel"])

    await Task.yield()
    // Over the open island: the same buttons, and a click on the card away from them reaches nothing under it.
    let overLog = TapLog()
    let overClock = Clock()
    let over = Screen(OpenIsland(banner: banner(card, log: overLog, clock: overClock), log: overLog), size: IslandMetrics.expandedSize)
    let overPatches = over.patches()
    let overSend = try pick(overPatches.sendButtons, 0).rect
    overClock.later()
    over.click(overSend)
    over.click(try pick(overPatches.cancelButtons, 0).rect)
    over.click(CGPoint(x: overSend.minX - 120, y: overSend.midY - 30))
    #expect(overLog.taps == ["send", "cancel"], "\(overLog.taps)")
    over.click(CGPoint(x: 10, y: IslandMetrics.expandedSize.height - 10))
    #expect(overLog.taps == ["send", "cancel", "under"], "the island under the card still takes its own clicks")
}

/// Words in source text that would make a button the default one, or bind it to the keyboard.
private func keyBindings(in text: String) -> [String] {
    [".keyboardShortcut(", ".defaultAction", "keyboardShortcut", "@FocusState", ".focused(", ".defaultFocus", ".onSubmit", ".onKeyPress", ".onExitCommand"]
        .filter { text.contains($0) }
}

@Test func sendIsNoDefaultButtonAndHasNoKeyboardShortcut() throws {
    // Return and Esc belong to the panel during the check step only (it takes the keyboard for it); the banner binds no key.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(contentsOf: root.appendingPathComponent("Sources/IslandUI/Voice/VoiceBanner.swift"), encoding: .utf8)
    #expect(text.count > 500, "read the real file")
    #expect(keyBindings(in: text).isEmpty, "VoiceBanner.swift binds a button to a key: \(keyBindings(in: text))")
    #expect(text.components(separatedBy: ".focusable(false)").count - 1 >= 3, "Send, Cancel and the X take no keyboard focus")
    #expect(text.components(separatedBy: ".accessibilityLabel(").count - 1 >= 3, "Send, Cancel and the X say what they do")
}

// MARK: Long and odd words

@Test @MainActor func aVeryLongTranscriptNeverMakesTheBannerGrowOrWider() async throws {
    let transcripts: [(String, String)] = [
        ("500 characters", String(String(repeating: "open the billing project and check it ", count: 14).prefix(500))),
        ("5,000 characters", String(String(repeating: "schedule a meeting with the whole team at five tomorrow ", count: 90).prefix(5_000))),
        ("glued run", String(repeating: "x\u{034F}", count: 2_500)),
        ("newlines", (1...200).map { "line \($0)" }.joined(separator: "\n") + String(repeating: "\r\n", count: 300) + "end"),
        ("controls and right-to-left", "\u{1B}[31m\u{7}\u{202E}open\u{202C} \u{2067}x\u{2069} שלום مرحبا 🙂👨‍👩‍👧‍👦 "
            + String(repeating: "e" + String(repeating: "\u{0301}\u{0316}", count: 60), count: 3) + " " + String(repeating: "מילה ", count: 300)),
    ]
    for phase in [VoicePhase.listening, .confirming] {
        let short = voiceCard(phase, transcript: "open safari", secondsLeft: 3)
        let size = NotchGeometry.voiceBannerSize(for: short)
        let shortScreen = closedScreen(short)
        let shortButtons = shortScreen.patches().buttons.map(\.rect)
        #expect(shortButtons.count == (phase == .confirming ? 2 : 0))
        let area = contentArea(for: short)
        let wave = phase == .listening ? waveformArea(for: short) : .null
        for (name, text) in transcripts {
            // The main actor is everyone's: give it back between pictures (other tests wait on it with a clock).
            await Task.yield()
            let what = "\(phase), \(name)"
            let card = voiceCard(phase, transcript: text, secondsLeft: 3)
            #expect(NotchGeometry.voiceBannerSize(for: card) == size, "\(what): the size depends on the phase alone")
            // What the banner would like to be, given nothing: never bigger than its frame.
            let wanted = NSHostingView(rootView: banner(card).inClosedIsland(topInset: notchInset)).fittingSize
            #expect(wanted.width <= size.width + 0.5 && wanted.height <= size.height + 0.5, "\(what): wants \(wanted) of \(size)")
            // Drawn in a black room beyond its frame: nothing at all outside the frame (anything that spilled would start at its edge).
            let room = Screen(banner(card).inClosedIsland(topInset: notchInset), size: size, room: overflowRoom)
            #expect(!room.hasInk(outside: CGRect(origin: .zero, size: size)), "\(what): something is drawn outside the \(size) frame")
            #expect(room.hasInk(outside: .null), "\(what): it drew something")
            // In the island: the buttons exactly where a short transcript has them, and the words never reach them or the X.
            let screen = closedScreen(card)
            #expect(screen.patches().buttons.map(\.rect) == shortButtons, "\(what): the buttons moved")
            let words = try #require(changes(shortScreen, screen, ignoring: wave), "\(what): the words are drawn")
            #expect(area.insetBy(dx: -1, dy: -1).contains(words), "\(what): the words leave the content area: \(words)")
            for button in shortButtons {
                #expect(!words.intersects(button.insetBy(dx: -2, dy: -2)), "\(what): the words reach a button: \(words) and \(button)")
            }
            if phase == .listening {
                #expect(!words.intersects(listeningCancel(for: card)), "\(what): the words reach the X: \(words)")
            }
        }
    }
    // Over the open island the card is as wide as the closed island's content and its padding, whatever the words.
    for phase in [VoicePhase.listening, .confirming] {
        let short = voiceCard(phase, transcript: "open", secondsLeft: 3)
        let long = voiceCard(phase, transcript: transcripts[1].1, secondsLeft: 3)
        let a = NSHostingView(rootView: banner(short).inOpenIsland(topPadding: 44)).fittingSize
        let b = NSHostingView(rootView: banner(long).inOpenIsland(topPadding: 44)).fittingSize
        #expect(a == b && a.width <= VoiceBanner.contentWidth(for: short) + 30, "\(phase): \(a) and \(b)")
    }
}

// MARK: Working, done and failed

@Test @MainActor func failedStepsShowARedCrossAndTheMessage() async throws {
    await Task.yield()                                          // give the shared main actor back first (see the Screen notes)
    let steps = [step("heard", "Heard it", .done), step("iterm", "Opening iTerm", .failed)]
    let message = VoiceFailure.itermMissing.message
    let card = voiceCard(.failed, steps: steps, message: message)
    #expect(NotchGeometry.voiceBannerSize(for: card) == CGSize(width: 440, height: 126))
    let screen = closedScreen(card)
    let area = contentArea(for: card)
    let pitch = VoiceBanner.rowHeight + VoiceBanner.rowSpacing
    let firstIcon = CGRect(x: area.minX, y: area.minY, width: 20, height: VoiceBanner.rowHeight)
    let secondIcon = firstIcon.offsetBy(dx: 0, dy: pitch)
    let icon = 40 * screen.scale * screen.scale

    // A green tick for the step that worked, a red cross for the one that failed.
    #expect(CGFloat(screen.pixels(of: IslandTheme.tasks, in: firstIcon)) > icon, "the green tick of Heard it")
    #expect(CGFloat(screen.pixels(of: IslandTheme.danger, in: secondIcon)) > icon, "the red cross of Opening iTerm")
    #expect(screen.pixels(of: IslandTheme.danger, in: firstIcon) == 0 && screen.pixels(of: IslandTheme.tasks, in: secondIcon) == 0)
    // The step's title beside its icon, on its own row.
    let title = try #require(changes(screen, closedScreen(voiceCard(.failed, steps: [steps[0], step("iterm", "Opening Arc", .failed)], message: message))))
    #expect(title.minX > secondIcon.maxX - 4 && title.minY >= secondIcon.minY - 2 && title.maxY <= secondIcon.maxY + 2, "\(title)")
    // The message under the steps.
    let words = try #require(changes(screen, closedScreen(voiceCard(.failed, steps: steps, message: VoiceFailure.automationDenied.message))),
                             "the message is drawn")
    #expect(words.minY >= secondIcon.maxY - 1 && area.insetBy(dx: -1, dy: -1).contains(words), "under the steps: \(words)")
    #expect(screen.patches().buttons.isEmpty, "a result has no buttons")

    await Task.yield()
    // A failure before any step (nothing heard, a permission refused) still shows a red cross, beside its message.
    let bare = voiceCard(.failed, transcript: "", message: VoiceFailure.microphoneDenied.message)
    let bareArea = contentArea(for: bare)
    let bareScreen = closedScreen(bare)
    #expect(CGFloat(bareScreen.pixels(of: IslandTheme.danger, in: CGRect(x: bareArea.minX, y: bareArea.minY, width: 20, height: bareArea.height))) > icon)
    let bareWords = try #require(changes(bareScreen, closedScreen(voiceCard(.failed, transcript: "", message: VoiceFailure.speechDenied.message))))
    #expect(bareWords.minX > bareArea.minX + 16 && bareArea.insetBy(dx: -1, dy: -1).contains(bareWords), "\(bareWords)")

    await Task.yield()
    // Done: green ticks. Working: the running step's spinner is drawn.
    let done = closedScreen(voiceCard(.done, steps: [steps[0], step("open", "Opening Safari", .done)], message: "Opened Safari"))
    #expect(CGFloat(done.pixels(of: IslandTheme.tasks, in: secondIcon)) > icon && done.pixels(of: IslandTheme.danger, in: area) == 0)
    let working = closedScreen(voiceCard(.working, steps: [steps[0], step("iterm", "Opening iTerm", .running)]))
    #expect(!working.isFlat(secondIcon.insetBy(dx: 2, dy: 1)) && working.pixels(of: IslandTheme.danger, in: area) == 0, "a spinner, not a cross")

    await Task.yield()
    // Steps and message made of the spoken words (an app's name, a search) are cut to one safe line; a long list shows the newest
    // steps, the failed one among them, and nothing outgrows the frame.
    let odd = "\u{202E}x\u{202C}\n" + String(repeating: "W", count: 3_000)
    let many = (0..<12).map { step("s\($0)", "Opening " + odd, $0 == 11 ? .failed : .done) }
    let tall = voiceCard(.failed, steps: many, message: "Could not open " + odd)
    let size = NotchGeometry.voiceBannerSize(for: tall)
    #expect(size == CGSize(width: 440, height: 240))
    let wanted = NSHostingView(rootView: banner(tall).inClosedIsland(topInset: notchInset)).fittingSize
    #expect(wanted.width <= size.width + 0.5 && wanted.height <= size.height + 0.5, "wants \(wanted) of \(size)")
    let room = Screen(banner(tall).inClosedIsland(topInset: notchInset), size: size, room: overflowRoom)
    #expect(!room.hasInk(outside: CGRect(origin: .zero, size: size)))
    let tallScreen = closedScreen(tall)
    #expect(CGFloat(tallScreen.pixels(of: IslandTheme.danger, in: contentArea(for: tall))) > icon, "the failed step is shown")
}

// MARK: Wired to the controller

@MainActor
private final class FakeListener: SpeechListening {
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var isRunning = false
    private var onEvent: (@MainActor (SpeechEvent) -> Void)?

    func start(onEvent: @escaping @MainActor (SpeechEvent) -> Void) {
        starts += 1
        isRunning = true
        self.onEvent = onEvent
    }

    func stop() {
        stops += 1
        isRunning = false
    }

    func push(_ event: SpeechEvent) { onEvent?(event) }
}

@MainActor
private final class FakeOpener: AppOpening {
    private(set) var asked: [String] = []
    var defaultBrowserName: String? { "Arc" }
    func openApp(named name: String) -> Bool {
        asked.append(name)
        return name.lowercased() == "safari"
    }
    func openURL(_ url: URL) -> Bool { false }
}

@MainActor
private final class NoITerm: ITermLaunching {
    var isInstalled: Bool { false }
    func run(command: String) async throws { throw VoiceFailure.itermMissing }
    func waitUntilConsumed(file: URL, timeout: TimeInterval) async -> Bool { false }
}

@MainActor
private func temporaryModel(in folder: URL) -> IslandModel {
    IslandModel(settings: SettingsStore(store: FileStore(url: folder.appendingPathComponent("settings.json"), defaultValue: IslandCore.Settings())))
}

private func temporaryFolder(_ name: String) -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Test @MainActor func theWiredBannerSendsAndCancelsThroughTheController() async throws {
    await Task.yield()                                          // give the shared main actor back first (see the Screen notes)
    let folder = temporaryFolder("voice-banner-wired")
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = temporaryModel(in: folder)
    model.settings.update { $0.voiceEnabled = true }
    let listener = FakeListener()
    let opener = FakeOpener()
    let voice = VoiceController(model: model, listener: listener, opener: opener, iterm: NoITerm(),
                                promptDirectory: folder.appendingPathComponent("prompts"), agentsConnected: { true },
                                schedule: { _, _ in {} })                           // no timer ever fires
    func hear(_ words: String) {
        voice.doubleTapped()
        listener.push(.partial(words))
        listener.push(.silence)
    }

    // Cancel: the banner goes, nothing was opened, the microphone is off.
    hear("open safari")
    let checking = try #require(model.voice)
    #expect(checking.phase == .confirming)
    let clock = Clock()
    let first = Screen(ClosedIsland(banner: VoiceBanner.wired(card: checking, voice: voice, now: { clock.now })),
                       size: NotchGeometry.voiceBannerSize(for: checking))
    let cancel = try pick(first.patches().cancelButtons, 0).rect
    first.click(cancel)
    #expect(model.voice == nil && opener.asked.isEmpty && !listener.isRunning)

    // Send: the command runs now.
    hear("open safari")
    let again = try #require(model.voice)
    let second = Screen(ClosedIsland(banner: VoiceBanner.wired(card: again, voice: voice, now: { clock.now })),
                        size: NotchGeometry.voiceBannerSize(for: again))
    let send = try pick(second.patches().sendButtons, 0).rect
    clock.later()
    second.click(send)
    #expect(opener.asked == ["safari"] && model.voice?.phase == .done && model.voice?.message == "Opened safari", "\(String(describing: model.voice))")
}

// MARK: The panel: Return and Esc, and the keyboard

private let phases: [VoicePhase?] = [nil, .listening, .confirming, .working, .done, .failed]

/// The panel's decision for one key (a moment after the check step began, nothing held, not typing, unless said otherwise).
private func keyAction(_ phase: VoicePhase?, _ code: UInt16, repeat isRepeat: Bool = false, _ modifiers: NSEvent.ModifierFlags = [],
                       after seconds: TimeInterval? = 5, typing: Bool = false) -> VoiceKeyHandling? {
    IslandPanelController.voiceKeyAction(phase: phase, keyCode: code, isRepeat: isRepeat, modifiers: modifiers,
                                         secondsSinceCheckStep: seconds, isTyping: typing)
}

@Test func returnSendsAndEscapeCancelsOnlyDuringTheCheckStepAndOnlyWhenMeant() {
    // The plain cases, a moment after the check step began.
    #expect(keyAction(.confirming, 36) == .send, "Return")
    #expect(keyAction(.confirming, 76) == .send, "the keypad's Enter")
    #expect(keyAction(.confirming, 53) == .cancel, "Escape")
    #expect(keyAction(.confirming, 0) == nil, "A is not the voice banner's business")
    for phase in phases where phase != .confirming {
        for code: UInt16 in [36, 76, 53, 0] {
            #expect(keyAction(phase, code) == nil, "\(String(describing: phase)), key \(code): only the check step has keys")
        }
    }

    // A key held down (Return held in another app, reaching the panel once it has the keyboard) is taken and does nothing.
    #expect(keyAction(.confirming, 36, repeat: true) == .swallow)
    #expect(keyAction(.confirming, 76, repeat: true) == .swallow)
    #expect(keyAction(.confirming, 53, repeat: true) == .swallow, "Esc ignores repeats too")

    // Return too soon after the check step began (typed for another app before the words could be read) is taken, not sent.
    #expect(keyAction(.confirming, 36, after: 0) == .swallow)
    #expect(keyAction(.confirming, 36, after: AnswerGate.seconds - 0.001) == .swallow)
    #expect(keyAction(.confirming, 36, after: AnswerGate.seconds) == .send, "exactly 0.7 s sends, as the click gate opens then")
    #expect(keyAction(.confirming, 76, after: AnswerGate.seconds - 0.001) == .swallow && keyAction(.confirming, 76, after: AnswerGate.seconds) == .send)
    #expect(keyAction(.confirming, 36, after: -1) == .swallow, "a key that went down before the step began")
    #expect(keyAction(.confirming, 36, after: nil) == .swallow, "before the step's start is known")
    #expect(keyAction(.confirming, 53, after: 0) == .cancel && keyAction(.confirming, 53, after: nil) == .cancel, "Esc is never held back")

    // With a modifier key held it is some other shortcut: not the voice banner's.
    for modifier in [.shift, .control, .option, .command, .function] as [NSEvent.ModifierFlags] {
        for code: UInt16 in [36, 76, 53] {
            #expect(keyAction(.confirming, code, modifier) == nil, "key \(code) with \(modifier.rawValue)")
        }
    }
    // Caps Lock, and the flag the keypad's own keys carry, are not modifier keys.
    #expect(keyAction(.confirming, 36, .capsLock) == .send && keyAction(.confirming, 53, .capsLock) == .cancel)
    #expect(keyAction(.confirming, 76, .numericPad) == .send)

    // A text box in the island being typed into keeps Return (the person clicks Send); Esc still cancels.
    #expect(keyAction(.confirming, 36, typing: true) == nil && keyAction(.confirming, 76, typing: true) == nil)
    #expect(keyAction(.confirming, 36, after: 0, typing: true) == nil, "not sent in the first moment either")
    #expect(keyAction(.confirming, 53, typing: true) == .cancel)

    // Every combination, against the rule spelled out case by case.
    func expected(_ phase: VoicePhase?, _ code: UInt16, _ isRepeat: Bool, _ modifiers: NSEvent.ModifierFlags, _ seconds: TimeInterval?,
                  _ typing: Bool) -> VoiceKeyHandling? {
        guard phase == .confirming else { return nil }
        let isReturn = code == 36 || code == 76
        guard isReturn || code == 53 else { return nil }
        if modifiers.contains(.shift) || modifiers.contains(.control) || modifiers.contains(.option) || modifiers.contains(.command)
            || modifiers.contains(.function) { return nil }
        if !isReturn { return isRepeat ? .swallow : .cancel }
        if typing { return nil }
        if isRepeat { return .swallow }
        if let seconds, seconds >= 0.7 { return .send }
        return .swallow
    }
    let modifierSets: [NSEvent.ModifierFlags] = [[], .shift, .command, .option, .control, .function, .capsLock, .numericPad, [.capsLock, .shift]]
    let times: [TimeInterval?] = [nil, -0.5, 0, 0.69, 0.7, 0.71, 5]
    for phase in phases {
        for code: UInt16 in [36, 76, 53, 0] {
            for isRepeat in [false, true] {
                for modifiers in modifierSets {
                    for seconds in times {
                        for typing in [false, true] {
                            #expect(keyAction(phase, code, repeat: isRepeat, modifiers, after: seconds, typing: typing)
                                    == expected(phase, code, isRepeat, modifiers, seconds, typing),
                                    "\(String(describing: phase)) key \(code) repeat \(isRepeat) modifiers \(modifiers.rawValue) after \(String(describing: seconds)) typing \(typing)")
                        }
                    }
                }
            }
        }
    }
}

@Test func theIslandTakesTheKeyboardForTheCheckStepAndGivesItBackOnlyWhenNothingRanOrItFailed() {
    // Listening never takes it: the person may be typing in another app.
    #expect(IslandPanelController.voiceKeyboardStep(from: nil, to: .listening) == nil)
    #expect(IslandPanelController.voiceKeyboardStep(from: .listening, to: .confirming) == .take)
    #expect(IslandPanelController.voiceKeyboardStep(from: .confirming, to: .confirming) == nil, "a tick of the countdown changes nothing")
    // Nothing ran (cancelled) or it failed: back to the app the person was in.
    #expect(IslandPanelController.voiceKeyboardStep(from: .confirming, to: nil) == .giveBack, "cancelled")
    #expect(IslandPanelController.voiceKeyboardStep(from: .confirming, to: .failed) == .giveBack)
    #expect(IslandPanelController.voiceKeyboardStep(from: .working, to: .failed) == .giveBack, "a step failed")
    // Sent: the app being opened (or iTerm) comes forward by itself; bringing the old app back could hide it.
    #expect(IslandPanelController.voiceKeyboardStep(from: .confirming, to: .working) == nil)
    #expect(IslandPanelController.voiceKeyboardStep(from: .confirming, to: .done) == nil)
    #expect(IslandPanelController.voiceKeyboardStep(from: .working, to: .done) == nil)
    // The banner going (6 s after done) lets go of whatever is still held, so nothing is held for ever.
    #expect(IslandPanelController.voiceKeyboardStep(from: .done, to: nil) == .giveBack)
    #expect(IslandPanelController.voiceKeyboardStep(from: .done, to: .listening) == nil, "a new session starts: still held for it")
    for old in phases {
        for new in phases {
            let expected: VoiceKeyboardStep?
            if new == .confirming {
                expected = old == .confirming ? nil : .take
            } else if old == new {
                expected = nil
            } else if new == nil || new == .failed {
                expected = .giveBack
            } else {
                expected = nil
            }
            #expect(IslandPanelController.voiceKeyboardStep(from: old, to: new) == expected,
                    "\(String(describing: old)) to \(String(describing: new))")
        }
    }
    // The island closing during the check step or a command that runs keeps the keyboard where it is (given back as above).
    for phase in phases {
        #expect(IslandPanelController.voiceDefersKeyboard(phase: phase) == (phase == .confirming || phase == .working || phase == .done),
                "\(String(describing: phase))")
    }
}

// MARK: Which banner shows

@Test @MainActor func theVoiceBannerIsShownOverAnAgentBannerAndACalendarAlert() {
    let folder = temporaryFolder("voice-banner-order")
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = temporaryModel(in: folder)
    let alert = EventAlert(eventID: "e", title: "Design review", start: Date(timeIntervalSinceReferenceDate: 800_000_600), colorHex: nil, meeting: nil)
    let agent = AgentCard(id: "a", kind: .permission, session: AgentSessionInfo(sessionID: "s", cwd: "/tmp/work"), label: "work", title: "t",
                          detail: "d", options: [], answerable: false, createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000))
    let card = voiceCard(.confirming, secondsLeft: 3)

    #expect(IslandBanner.shown(in: model) == nil)
    model.showAlert(alert)
    #expect(IslandBanner.shown(in: model) == .alert(alert))
    model.showVoice(card)
    #expect(IslandBanner.shown(in: model) == .voice(card), "the voice banner over a calendar alert")
    model.showAgentBanner(agent, more: 0)
    #expect(IslandBanner.shown(in: model) == .voice(card), "and over an agent's banner")
    model.dismissVoice()
    #expect(IslandBanner.shown(in: model) == .agent(agent))
    model.dismissAgentBanner()
    #expect(IslandBanner.shown(in: model) == .alert(alert), "the alert is shown again once the others have gone")
    // The closed island's frame follows the same order.
    model.showVoice(card)
    #expect(IslandPanelController.bannerSize(for: model) == NotchGeometry.voiceBannerSize(for: card))
}

@Test func theRootViewTakesEveryBannerFromTheOneOrder() throws {
    // The closed island, the open island and the focus card (which shows `openAlert`) all choose with `IslandBanner.shown`, so none
    // can show a calendar alert or an agent's banner over the voice banner.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let file = try String(contentsOf: root.appendingPathComponent("Sources/IslandUI/Shell/RootView.swift"), encoding: .utf8)
    // The view itself: from `struct RootView` to the next type (`IslandBanner`, which holds the order, is above it).
    let start = try #require(file.range(of: "struct RootView: View {"), "RootView is in the file")
    let end = file.range(of: "\nstruct ", range: start.upperBound..<file.endIndex)?.lowerBound ?? file.endIndex
    let text = String(file[start.lowerBound..<end])
    #expect(text.count > 1_000, "read the real view")
    #expect(text.components(separatedBy: "IslandBanner.shown(in: model)").count - 1 >= 2, "islandBody and openAlert both use the order")
    for direct in ["model.alert", "model.agentBanner", "model.voice"] {
        #expect(!text.contains(direct), "RootView reads \(direct) itself, outside the order")
    }
    #expect(text.contains("openAlert(topPadding: 30)"), "the focus card shows the open island's banner")
}

// MARK: Made by IslandServices

@MainActor
private final class FakeServer: AgentServing {
    var onMessage: (@Sendable (AgentConnectionID, AgentWireMessage) -> Void)?
    var onClose: (@Sendable (AgentConnectionID) -> Void)?
    func start() throws {}
    func stop() {}
    func reply(_ r: AgentWireReply, to id: AgentConnectionID) -> Bool { false }
}

@MainActor
private final class FakeApps: AgentAppSwitching {
    var frontmostBundleID: String?
    func bringToFront(bundleID: String) -> Bool { false }
}

@MainActor
private func agents(model: IslandModel, folder: URL) -> AgentsController {
    AgentsController(model: model, server: FakeServer(), settingsFile: folder.appendingPathComponent("claude/settings.json"),
                     helperPath: "/Applications/Island.app/Contents/MacOS/island-hook", socketPath: folder.appendingPathComponent("s").path,
                     apps: FakeApps(), schedule: { _, _ in {} }, isMissionControlActive: { false })
}

@Test @MainActor func makingTheVoiceAssistantStartsNothingAndKeepsPromptsInsideTheDataFolder() {
    let support = temporaryFolder("voice-banner-services")
    defer { try? FileManager.default.removeItem(at: support) }
    let model = temporaryModel(in: support)
    let prompts = IslandServices.voicePromptDirectory(in: support)
    #expect(prompts.path == support.appendingPathComponent("voice/prompts").path, "a folder of its own inside the data folder: \(prompts.path)")

    // Made as IslandServices makes it: no microphone, no folder written, no banner.
    let listener = FakeListener()
    let voice = IslandServices.makeVoice(model: model, supportDirectory: support, agents: agents(model: model, folder: support),
                                         listener: listener, opener: SystemAppOpener(), iterm: SystemITermLauncher())
    #expect(listener.starts == 0 && listener.stops == 0, "nothing touched the microphone")
    #expect(voice.card == nil && model.voice == nil && !voice.isBusy)
    #expect(!FileManager.default.fileExists(atPath: support.appendingPathComponent("voice").path), "no folder is made until a prompt is written")
    // Voice is off until the person turns it on: even a double-tap starts nothing.
    voice.doubleTapped()
    #expect(listener.starts == 0 && model.voice == nil)
    // With the real listener (what IslandServices passes) making it is just as quiet: its microphone is only opened by `start`.
    let real = IslandServices.makeVoice(model: model, supportDirectory: support, agents: agents(model: model, folder: support),
                                        listener: SystemSpeechListener(), opener: SystemAppOpener(), iterm: SystemITermLauncher())
    #expect(real.card == nil && model.voice == nil && !real.isBusy)
}

@Test @MainActor func theVoiceAssistantAsksTheAgentsControllerWhetherClaudeCodeIsConnected() throws {
    let folder = temporaryFolder("voice-banner-agents")
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = temporaryModel(in: folder)
    let controller = agents(model: model, folder: folder)
    let isConnected = IslandServices.voiceAgentsConnected(controller)
    controller.start()
    #expect(controller.connection == .notConnected && !isConnected())
    // The very state the Agents tab's Connect button shows, read when asked (not a copy made at launch).
    try controller.connect()
    #expect(controller.connection == .connected && isConnected())
    try controller.disconnect()
    #expect(controller.connection == .notConnected && !isConnected())
}
