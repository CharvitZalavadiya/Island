import AppKit
import SwiftUI
import IslandCore

/// Settings › Voice assistant: the switch, what it needs from macOS, and the folder a spoken request starts Claude Code in.
///
/// The switch only writes `voiceEnabled`; `VoiceTrigger` follows it (on starts watching the Control key, off stops it and ends
/// any session). The folder matters because a Claude session reaches only the tools of the project it starts in (its
/// `.mcp.json`), so it is chosen here rather than guessed. What the buttons write is in static functions, so it is tested
/// without showing a window or a file chooser.
struct VoiceSettingsSection: View {
    let settings: SettingsStore

    var body: some View {
        let folder = settings.settings.voiceFolder
        Section("Voice assistant") {
            Toggle("Double-tap Control to talk", isOn: Self.enabledBinding(settings))
            Text("Double-tap Control, say what you want, and Island opens it or hands it to Claude Code in a new iTerm window. It needs the Microphone, Speech Recognition and Input Monitoring, and permission to control iTerm; macOS asks for each the first time. Speech is recognised on this Mac only, and the sound is never kept.")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Folder for new Claude sessions") {
                HStack {
                    Text(Self.folderLabel(folder))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(folder.isEmpty ? Color.secondary : Color.primary)
                        .help(folder)
                    Button("Choose…") { Self.chooseFolder(settings: settings, pick: Self.pickFolder) }
                }
            }
            Text("A request Island cannot do itself starts Claude Code in this folder, so it can use that project's tools.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The switch: saves `voiceEnabled` the moment it changes.
    static func enabledBinding(_ settings: SettingsStore) -> Binding<Bool> {
        Binding(get: { settings.settings.voiceEnabled }, set: { on in settings.update { $0.voiceEnabled = on } })
    }

    /// The chosen folder as shown, with the home folder as "~"; "None chosen" until one is.
    static func folderLabel(_ path: String) -> String {
        path.isEmpty ? "None chosen" : (path as NSString).abbreviatingWithTildeInPath
    }

    /// Asks `pick` for a folder (it starts at the folder already chosen, if any) and saves it as `voiceFolder`; a cancelled
    /// choice (nil) leaves it as it was.
    @MainActor
    static func chooseFolder(settings: SettingsStore, pick: (_ startingAt: URL?) -> URL?) {
        let current = settings.settings.voiceFolder
        guard let chosen = pick(current.isEmpty ? nil : URL(fileURLWithPath: current, isDirectory: true)) else { return }
        settings.update { $0.voiceFolder = chosen.path }
    }

    /// The system's folder chooser: folders only, one at a time.
    @MainActor
    static func pickFolder(startingAt: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose the folder Claude Code starts in for a spoken request."
        panel.directoryURL = startingAt
        return panel.runModal() == .OK ? panel.url : nil
    }
}
