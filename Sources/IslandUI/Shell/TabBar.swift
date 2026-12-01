import SwiftUI
import AppKit

struct TabBar: View {
    @Bindable var model: IslandModel
    var openSettings: () -> Void = {}
    /// A newer version of Island is out (its number): the gear menu says so and opens Settings, where it can be installed.
    var updateVersion: String?

    var body: some View {
        // 14 tab icons and four buttons must fit the usual island's width (see IslandMetrics.expandedSize).
        HStack(spacing: 3) {
            ForEach(model.orderedTabs, id: \.self) { tab in
                Button {
                    model.selectedTab = tab
                } label: {
                    TabIcon(tab: tab)
                        .foregroundStyle(model.selectedTab == tab ? tab.color : Color.white.opacity(0.75))
                        .frame(width: 28, height: 26)
                        .background(model.selectedTab == tab ? tab.color.opacity(0.2) : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                        // A count of what waits for the person: only drawn over the icon, so it never changes the bar's layout.
                        .overlay(alignment: .topTrailing) { badge(for: tab) }
                }
                .buttonStyle(.plain)
                .focusable(false)   // keyboard focus must never land on a tab by itself
                .help(help(for: tab))
            }
            Spacer(minLength: 0)
            // Max and Pin are about the island hanging from the notch; they mean nothing in focus mode.
            if !model.isFocusView {
                Button {
                    model.isMax.toggle()
                } label: {
                    Image(systemName: model.isMax ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .foregroundStyle(model.isMax ? IslandTheme.accent : Color.white)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(model.isMax ? "Back to the usual size" : "Max: open the island big, on most of the screen")
            }
            Button {
                model.isFocusView.toggle()
            } label: {
                Image(systemName: "rectangle.center.inset.filled")
                    .foregroundStyle(model.isFocusView ? IslandTheme.accent : Color.white)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(model.isFocusView
                ? "Leave focus mode (or press Esc, or click outside)"
                : "Focus mode: a big card in the middle of the screen, everything else blurred")
            if !model.isFocusView {
                Button {
                    model.isPinned.toggle()
                } label: {
                    Image(systemName: model.isPinned ? "pin.fill" : "pin")
                        .foregroundStyle(model.isPinned ? IslandTheme.pin : Color.white)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(model.isPinned ? "Unpin: let the island close again" : "Pin: keep the island open")
            }
            Menu {
                if let updateVersion {
                    Button("Update to \(updateVersion)…") { openSettings() }
                    Divider()
                }
                Button("Settings…") { openSettings() }
                Divider()
                Button("Quit Island") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
                    .frame(width: 30, height: 26)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Island")
        }
        .foregroundStyle(.white)
    }

    /// The count shown on a tab, if it has one: the Agents tab's waiting requests.
    private func badgeText(for tab: IslandTab) -> String? {
        tab == .agents ? AgentText.badgeText(pending: model.agentPendingCount) : nil
    }

    @ViewBuilder
    private func badge(for tab: IslandTab) -> some View {
        if let text = badgeText(for: tab) {
            Text(text)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.black)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 4)
                .frame(minWidth: 13, minHeight: 13)
                .background(tab.color, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.black, lineWidth: 1.5))
                .offset(x: 3, y: -2)
                .allowsHitTesting(false)
        }
    }

    private func help(for tab: IslandTab) -> String {
        let waiting = badgeText(for: tab) == nil ? 0 : model.agentPendingCount
        return waiting > 0 ? "\(tab.title): \(waiting) waiting" : tab.title
    }
}

/// A tab's icon: its SF Symbol, or for GitHub the GitHub mark (there is no GitHub symbol in SF Symbols).
struct TabIcon: View {
    let tab: IslandTab

    var body: some View {
        if tab == .github {
            GitHubMarkView(size: 15)
        } else {
            Image(systemName: tab.symbol)
        }
    }
}
