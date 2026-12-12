import AppKit
import SwiftUI
import IslandCore

/// The cards, one above the other. The window around it (see `WidgetWindowPresenter`) is exactly as big as this.
struct WidgetBoardView: View {
    let board: WidgetBoardController

    static let width: CGFloat = 320

    var body: some View {
        VStack(spacing: 10) {
            ForEach(board.cards) { card in
                switch card {
                case .nowPlaying(let track): NowPlayingCard(board: board, track: track)
                case .keepAwake(let info): WidgetKeepAwakeCard(board: board, info: info)
                case .nextEvent(let event): NextEventCard(event: event)
                case .focusTimer(let info): FocusTimerCard(info: info)
                case .tasks(let info): TasksCard(info: info)
                case .systemStats(let info): StatsCard(info: info)
                }
            }
        }
        .frame(width: Self.width)
        .padding(10)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        // The lyrics are looked up (when switched on) as the song changes, and only while the board is up.
        .task(id: board.lyricsKey) { board.updateLyrics() }
    }
}

// MARK: The card frame

private struct CardFrame<Content: View>: View {
    let kind: WidgetCardKind
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 20))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.14), lineWidth: 1))
    }
}

private func label(_ text: String, symbol: String, tint: Color) -> some View {
    HStack(spacing: 6) {
        Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(tint)
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
    }
}

// MARK: Now playing

private struct NowPlayingCard: View {
    let board: WidgetBoardController
    let track: NowPlayingTrack
    @State private var showLyrics = false

    private var controller: NowPlayingController { board.nowPlaying }
    private static let skipSeconds: TimeInterval = 10

    var body: some View {
        CardFrame(kind: .nowPlaying) {
            HStack(spacing: 6) {
                if let icon = controller.sourceIcon {
                    Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                } else {
                    Image(systemName: "music.note").font(.system(size: 11, weight: .bold)).foregroundStyle(IslandTheme.tools)
                }
                Text(controller.sourceName ?? "Now playing")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                Spacer(minLength: 4)
                if board.foundLyrics != nil { lyricsButton }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                if let artist = track.artist {
                    Text(artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
            }
            if showLyrics, let lyrics = board.foundLyrics { LyricsView(lyrics: lyrics, track: track) }
            SeekBar(track: track, tint: IslandTheme.tools) { controller.seek(to: $0) }
            controls
        }
        .onChange(of: track.title) { _, _ in showLyrics = false }       // another song: its own lyrics
    }

    private var lyricsButton: some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { showLyrics.toggle() } } label: {
            HStack(spacing: 4) {
                Image(systemName: "quote.bubble.fill").font(.system(size: 10, weight: .bold))
                Text("Lyrics").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(showLyrics ? Color.black : IslandTheme.tools)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(showLyrics ? IslandTheme.tools : IslandTheme.tools.opacity(0.2), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(showLyrics ? "Hide the lyrics" : "Show the lyrics")
    }

    private var controls: some View {
        HStack(spacing: 18) {
            if track.canPrevious {
                key("backward.fill", help: "Previous track") { controller.send(.previousTrack) }
            } else {
                key("gobackward.10", help: "Back 10 seconds", enabled: track.isSeekable) { controller.skip(by: -Self.skipSeconds) }
            }
            key(track.isPlaying ? "pause.fill" : "play.fill", size: 20, help: track.isPlaying ? "Pause" : "Play") { controller.send(.togglePlayPause) }
            if track.canNext {
                key("forward.fill", help: "Next track") { controller.send(.nextTrack) }
            } else {
                key("goforward.10", help: "Forward 10 seconds", enabled: track.isSeekable) { controller.skip(by: Self.skipSeconds) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func key(_ symbol: String, size: CGFloat = 16, help: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 0.95 : 0.3))
                .frame(width: 36, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

/// The lyrics: timed ones follow the song, with the line being sung bright (a few lines around it); plain ones scroll.
private struct LyricsView: View {
    let lyrics: Lyrics
    let track: NowPlayingTrack

    private struct Row: Identifiable {
        var id: Int
        var text: String
        var isCurrent: Bool
    }

    var body: some View {
        Group {
            if lyrics.isSynced {
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    let current = lyrics.currentIndex(at: track.elapsed(at: context.date))
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(rows(around: current)) { row in
                            Text(row.text.isEmpty ? "♪" : row.text)
                                .font(.system(size: row.isCurrent ? 14 : 12, weight: row.isCurrent ? .bold : .regular))
                                .foregroundStyle(.white.opacity(row.isCurrent ? 1 : 0.45))
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: current)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else {
                ScrollView {
                    Text(lyrics.lines.map(\.text).joined(separator: "\n"))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
            }
        }
        .frame(height: 112, alignment: .top)
        .clipped()
    }

    /// Four lines: the one being sung and the next ones (and the one before it, once the song is under way).
    private func rows(around current: Int?) -> [Row] {
        let start = max(0, (current ?? 0) - (current == nil ? 0 : 1))
        return (start..<min(start + 4, lyrics.lines.count)).map { index in
            Row(id: index, text: lyrics.lines[index].text, isCurrent: index == current)
        }
    }
}

// MARK: The other cards

private struct WidgetKeepAwakeCard: View {
    let board: WidgetBoardController
    let info: WidgetCard.AwakeInfo

    var body: some View {
        CardFrame(kind: .keepAwake) {
            label("Keep awake", symbol: "cup.and.saucer.fill", tint: IslandTheme.keepAwake)
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keeping your Mac awake").font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 4)
                Button { board.stopKeepingAwake() } label: {
                    Text("Turn off")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(IslandTheme.keepAwake)
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .background(IslandTheme.keepAwake.opacity(0.2), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Let the Mac sleep again")
            }
            if let fraction = info.fraction {
                Capsule().fill(.white.opacity(0.12)).frame(height: 4)
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in Capsule().fill(IslandTheme.keepAwake).frame(width: proxy.size.width * min(max(fraction, 0), 1)) }
                    }
            }
        }
    }

    private var detail: String {
        guard let remaining = info.remaining else { return "Until you turn it off" }
        let minutes = Int((max(remaining, 0) / 60).rounded(.up))
        if minutes < 1 { return "Less than a minute left" }
        if minutes < 60 { return "\(minutes) min left" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h left" : "\(hours) h \(rest) min left"
    }
}

private struct NextEventCard: View {
    let event: WidgetCard.NextEvent

    var body: some View {
        CardFrame(kind: .nextEvent) {
            label("Next event", symbol: "calendar", tint: IslandTheme.accent)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title ?? (event.isNow ? "An event is on" : "An event is coming up"))
                        .font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    Text(when(at: context.date)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
            }
        }
    }

    private func when(at date: Date) -> String {
        let minutes = Int((event.start.timeIntervalSince(date) / 60).rounded(.up))
        if minutes <= 0 { return "Now" }
        if minutes < 60 { return "In \(minutes) min" }
        return "At \(event.start.formatted(date: .omitted, time: .shortened))"
    }
}

private struct FocusTimerCard: View {
    let info: WidgetCard.FocusInfo

    var body: some View {
        CardFrame(kind: .focusTimer) {
            label(title, symbol: "timer", tint: IslandTheme.focus)
            Text(info.isStopwatch ? ClockFormat.stopwatch(info.seconds) : ClockFormat.countdown(info.seconds))
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(info.isPaused ? .white.opacity(0.5) : .white)
        }
    }

    private var title: String {
        let phase: String = switch info.phase {
        case .focus: "Focus"
        case .shortBreak: "Short break"
        case .longBreak: "Long break"
        }
        return info.isPaused ? "\(phase) (paused)" : phase
    }
}

private struct TasksCard: View {
    let info: WidgetCard.TaskInfo

    private static let rowHeight: CGFloat = 16
    private static let rowSpacing: CGFloat = 4

    /// Every task that is left, one line each. The list is as tall as it needs to be, up to about half the screen (a very long
    /// list then scrolls), so the board never grows off the screen.
    private var titles: some View {
        let rows = CGFloat(info.titles.count)
        let natural = rows * Self.rowHeight + max(rows - 1, 0) * Self.rowSpacing
        let room = max((NSScreen.main?.frame.height ?? 800) * 0.5, 160)
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                ForEach(Array(info.titles.enumerated()), id: \.offset) { _, title in
                    Text(title).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                        .frame(height: Self.rowHeight, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: min(natural, room))
    }

    var body: some View {
        CardFrame(kind: .tasks) {
            label("Tasks", symbol: "checklist", tint: IslandTheme.tasks)
            Text(info.count == 1 ? "1 task to do" : "\(info.count) tasks to do").font(.system(size: 15, weight: .semibold))
            if !info.titles.isEmpty { titles }
        }
    }
}

private struct StatsCard: View {
    let info: WidgetCard.StatsInfo

    var body: some View {
        CardFrame(kind: .systemStats) {
            label("System", symbol: "cpu", tint: IslandTheme.statCPU)
            meter("Processor", fraction: info.cpu, tint: IslandTheme.statCPU)
            meter("Memory", fraction: info.memory, tint: IslandTheme.statMemory)
        }
    }

    private func meter(_ title: String, fraction: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                Spacer()
                Text(String(format: "%.0f%%", min(max(fraction, 0), 1) * 100)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            Capsule().fill(.white.opacity(0.12)).frame(height: 4)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in Capsule().fill(tint).frame(width: proxy.size.width * min(max(fraction, 0), 1)) }
                }
        }
    }
}
