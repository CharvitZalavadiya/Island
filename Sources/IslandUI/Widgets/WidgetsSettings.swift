import SwiftUI
import UniformTypeIdentifiers
import IslandCore

/// The Widgets tool's settings, inside a `ToolPopup`: which cards the board has and in what order, where it sits, lyrics, how much
/// it shows on the lock screen, and a preview.
struct WidgetsSettings: View {
    let board: WidgetBoardController
    /// The card row being dragged right now (see `TabDropDelegate`, the same one the tab list in Settings uses).
    @State private var dragging: String?

    /// The usual Tools tab is 232 points tall; under the header that leaves about this much, so the lists scroll inside it. In Max and
    /// focus mode the popup is much taller, and the lists use all of it.
    private static let listHeight: CGFloat = 164

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Cards").font(.system(size: 12, weight: .semibold))
                    ForEach(board.order, id: \.self) { kind in row(kind) }
                    Text("Drag a card by its handle to change the order.").font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                    statusNote
                }
            }
            .scrollIndicators(.hidden)
            .frame(minHeight: 0, idealHeight: Self.listHeight, maxHeight: .infinity, alignment: .top)
            .frame(maxWidth: .infinity, alignment: .topLeading)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    positionGrid
                    option("Lyrics", isOn: board.lyricsEnabled, set: board.setLyrics,
                           detail: "Looks the song up on lrclib.net: its title, artist, album and length are sent there. Off, nothing is sent.")
                    option("Titles on the lock screen", isOn: board.showsDetails, set: board.setShowsDetails,
                           detail: "Anyone at the locked Mac could read event and task titles. Off, only times and counts show.")
                    PillButton(title: board.presentation == .preview ? "Showing…" : "Preview for 10 seconds") { board.preview() }
                        .disabled(board.presentation == .lockScreen)
                }
            }
            .scrollIndicators(.hidden)
            .frame(minHeight: 0, idealHeight: Self.listHeight, maxHeight: .infinity, alignment: .top)
            .frame(width: 232, alignment: .topLeading)
        }
        .layoutPriority(1)
    }

    /// One card: a handle to drag it by (as in the tab list in Settings), its name, and its switch.
    private func row(_ kind: WidgetCardKind) -> some View {
        let order = board.order.map(\.rawValue)
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.35))
                    .help("Drag to change the order")
                Image(systemName: kind.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(IslandTheme.widgets).frame(width: 16)
                Text(kind.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            }
            .opacity(board.isOn(kind) ? 1 : 0.55)
            .contentShape(Rectangle())
            .onDrag {
                dragging = kind.rawValue
                return NSItemProvider(object: kind.rawValue as NSString)
            }
            Spacer(minLength: 4)
            Toggle(kind.title, isOn: Binding(get: { board.isOn(kind) }, set: { board.setCard(kind, on: $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(IslandTheme.widgets)
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(Color.white.opacity(dragging == kind.rawValue ? 0.14 : 0.07), in: RoundedRectangle(cornerRadius: 8))
        .help(kind.summary)
        .onDrop(
            of: [UTType.text],
            delegate: TabDropDelegate(target: kind.rawValue, dragging: $dragging, order: order) { newOrder in
                withAnimation(.snappy(duration: 0.2)) { board.setOrder(WidgetCards.order(from: newOrder)) }
            })
    }

    /// Nine tiles, laid out like the screen: the one that is lit is where the cards go.
    private var positionGrid: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Position").font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 4)
                Text(board.position.title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(IslandTheme.widgets)
            }
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: 3) {
                        ForEach(WidgetPosition.grid[row], id: \.self) { place in tile(place) }
                    }
                }
            }
            .padding(5)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func tile(_ place: WidgetPosition) -> some View {
        let chosen = place == board.position
        return Button { board.setPosition(place) } label: {
            RoundedRectangle(cornerRadius: 4)
                .fill(chosen ? IslandTheme.widgets : Color.white.opacity(0.14))
                .frame(width: 44, height: 24)
                .overlay {
                    if chosen { Image(systemName: "rectangle.stack.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.black.opacity(0.7)) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(place.title)
    }

    private func option(_ title: String, isOn: Bool, set: @escaping (Bool) -> Void, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: Binding(get: { isOn }, set: set))
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(IslandTheme.widgets)
                .font(.system(size: 11.5, weight: .medium))
            Text(detail).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What the last lock did, and the plain truth about how this works.
    private var statusNote: some View {
        VStack(alignment: .leading, spacing: 3) {
            switch board.lastLock {
            case .never: EmptyView()
            case .shown:
                Text("The last time the Mac locked, Island put the cards over the lock screen.").foregroundStyle(IslandTheme.tasks)
            case .unavailable:
                Text("The last time the Mac locked, macOS would not let Island draw over the lock screen, so nothing was shown.").foregroundStyle(IslandTheme.keepAwake)
            }
            Text("Drawing over the lock screen uses private macOS calls, so a macOS update can stop it. It is only a display: it cannot unlock the Mac.")
                .foregroundStyle(.white.opacity(0.45))
        }
        .font(.system(size: 10))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 2)
    }
}
