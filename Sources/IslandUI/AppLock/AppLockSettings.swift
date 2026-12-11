import AppKit
import SwiftUI
import UniformTypeIdentifiers
import IslandCore

/// App lock's settings, inside a `ToolPopup`: which apps and websites ask, the password, and when each asks again. While the lock is on,
/// changing any of it first needs Touch ID or the password (otherwise anyone at the Mac could switch the lock off), and it asks
/// again every time this is closed.
struct AppLockSettings: View {
    let controller: AppLockController

    var body: some View {
        Group {
            if controller.needsUnlockForSettings {
                AppLockGate(controller: controller)
            } else if !controller.hasPassword {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Choose a password. The apps and websites you lock ask for it, or for Touch ID, when you open them.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                    SetPasswordForm(controller: controller, buttonTitle: "Save and turn on")
                        .frame(maxWidth: 300, alignment: .leading)
                }
            } else {
                AppLockMain(controller: controller)
            }
        }
        .onDisappear { controller.lockSettings() }
    }
}

/// "Show it is you": the password, Touch ID, or the Mac's own password (for someone who forgot the App lock one).
private struct AppLockGate: View {
    let controller: AppLockController
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("App lock is on. Show it is you to change its settings.")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.65))
            HStack(spacing: 8) {
                SecureField("Password", text: $password)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .frame(width: 190, height: 28)
                    .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .onSubmit(submit)
                PillButton(title: "Unlock", prominent: true, tint: IslandTheme.appLock, height: 28, action: submit)
                if controller.touchIDOffered {
                    Button { controller.unlockSettingsWithTouchID() } label: {
                        Image(systemName: "touchid")
                            .font(.system(size: 16))
                            .foregroundStyle(IslandTheme.appLock)
                            .frame(width: 28, height: 28)
                            .background(IslandTheme.appLock.opacity(0.16), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Use Touch ID")
                }
            }
            if let message = controller.message {
                Text(message).font(.system(size: 11)).foregroundStyle(IslandTheme.danger)
            }
            HStack(spacing: 8) {
                PillButton(title: "Use Mac password") { controller.unlockSettingsWithMacPassword() }
                Text("Forgot the password? Your Mac's own password works too.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    private func submit() {
        let typed = password
        password = ""
        controller.unlockSettings(password: typed)
    }
}

/// Two boxes for a new password and a button to keep it.
private struct SetPasswordForm: View {
    let controller: AppLockController
    let buttonTitle: String
    var onSaved: () -> Void = {}
    @State private var first = ""
    @State private var second = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            field("New password", text: $first)
            field("Same password again", text: $second)
            HStack(spacing: 8) {
                PillButton(title: buttonTitle, prominent: true, tint: IslandTheme.appLock, action: save)
                if let problem {
                    Text(problem).font(.system(size: 10.5)).foregroundStyle(IslandTheme.danger).lineLimit(2)
                }
            }
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        SecureField(title, text: text)
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .onSubmit(save)
    }

    private func save() {
        switch controller.setPassword(first, repeated: second) {
        case .saved:
            first = ""
            second = ""
            problem = nil
            onSaved()
        case .tooShort: problem = "Use at least \(AppLockPassword.minimumLength) characters."
        case .doesNotMatch: problem = "The two passwords are not the same."
        case .couldNotSave: problem = "Island could not save the password."
        case .locked: problem = "Unlock the settings first."
        }
    }
}

private struct AppLockMain: View {
    let controller: AppLockController
    @State private var changingPassword = false
    @State private var newSite = ""

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            apps
                .frame(maxWidth: .infinity, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 8) {
                if changingPassword {
                    SetPasswordForm(controller: controller, buttonTitle: "Save") { changingPassword = false }
                    PillButton(title: "Cancel") { changingPassword = false }
                } else {
                    if controller.touchIDAvailable {
                        Toggle("Touch ID", isOn: Binding(get: { controller.touchIDOffered }, set: { controller.setTouchID($0) }))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .tint(IslandTheme.appLock)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    PillButton(title: "Change password…") { changingPassword = true }
                    Text("Each app and website asks again after the time set beside it. Works only while Island runs: quit Island and they open without a password.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 214, alignment: .leading)
        }
        .layoutPriority(1)
    }

    private var apps: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                appsSection
                sitesSection
                if let message = controller.message {
                    Text(message).font(.system(size: 10.5)).foregroundStyle(IslandTheme.danger)
                }
            }
        }
        .scrollIndicators(.hidden)
        // The usual Tools tab is 232 points tall; under the header that leaves about this much, so the lists scroll inside it. In
        // Max and focus mode the popup is much taller, and the lists use all of it.
        .frame(minHeight: 0, idealHeight: Self.listHeight, maxHeight: .infinity, alignment: .top)
    }

    private static let listHeight: CGFloat = 164

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Locked apps").font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 8)
                addMenu
            }
            if controller.lockedApps.isEmpty {
                Text("None yet. Add the apps that should ask for Touch ID or the password when you open them.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 4) {
                    ForEach(controller.lockedApps) { app in
                        LockRow(
                            icon: .app(app.id), name: app.name, delay: controller.delay(forApp: app.id), site: false,
                            setDelay: { controller.setDelay($0, forApp: app.id) }, remove: { controller.removeApp(app.id) },
                            removeHelp: "Stop locking \(app.name)")
                    }
                }
            }
        }
    }

    private var sitesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Locked websites").font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 8)
            }
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "globe").font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                    SearchField(
                        text: $newSite, placeholder: "web.whatsapp.com", focusesOnAppear: false,
                        onSubmit: addSite, onCancel: { newSite = "" })
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Color.white.opacity(0.1), in: Capsule())
                PillButton(title: "Add site", prominent: true, tint: IslandTheme.appLock, height: 26, action: addSite)
            }
            if controller.lockedSites.isEmpty {
                Text("None yet. A locked website, and every page under it, asks for Touch ID or the password in Island's browser and in Safari, Brave, Chrome, Edge, Arc, Vivaldi and Opera. Firefox cannot be read.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 4) {
                    ForEach(controller.lockedSites, id: \.self) { entry in
                        LockRow(
                            icon: .site, name: entry, delay: controller.delay(forSite: entry), site: true,
                            setDelay: { controller.setDelay($0, forSite: entry) }, remove: { controller.removeSite(entry) },
                            removeHelp: "Stop locking \(entry)")
                    }
                }
            }
            if !controller.browserAccessProblems.isEmpty { browserAccessNotice }
        }
    }

    /// A browser Island may not read the open page of: websites cannot be locked in it until the person allows it.
    private var browserAccessNotice: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Island is not allowed to see which page is open in \(controller.browserAccessProblems.joined(separator: ", ")), so websites are not locked there yet. Turn Island on for it in System Settings, Privacy & Security, Automation.")
                .font(.system(size: 10.5))
                .foregroundStyle(IslandTheme.keepAwake)
                .fixedSize(horizontal: false, vertical: true)
            PillButton(title: "Open Automation settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) }
            }
        }
    }

    private func addSite() {
        if controller.addSite(newSite) { newSite = "" }
    }

    private var addMenu: some View {
        Menu {
            let candidates = controller.candidates()
            ForEach(candidates) { app in
                Button { controller.addApp(bundleID: app.id, name: app.name) } label: {
                    Label { Text(app.name) } icon: { Image(nsImage: AppIcons.icon(forBundleID: app.id)) }
                }
            }
            if !candidates.isEmpty { Divider() }
            Button("Other app…") { chooseApp() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                Text("Add app")
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(IslandTheme.appLock)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(IslandTheme.appLock.opacity(0.18), in: Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.title = "Choose an app to lock"
        panel.prompt = "Lock"
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.level = IslandWindowLevel.dialog              // above the island, which may be a big card in focus mode
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { controller.addApp(at: url) }
    }
}

/// One locked app or website: what it is, when it asks again (a menu), and a button to stop locking it.
private struct LockRow: View {
    enum Icon {
        case app(String)
        case site
    }

    let icon: Icon
    let name: String
    let delay: AppLockDelay
    let site: Bool
    let setDelay: (AppLockDelay) -> Void
    let remove: () -> Void
    let removeHelp: String

    var body: some View {
        HStack(spacing: 8) {
            switch icon {
            case .app(let id): Image(nsImage: AppIcons.icon(forBundleID: id)).resizable().frame(width: 18, height: 18)
            case .site: Image(systemName: "globe").font(.system(size: 13)).foregroundStyle(IslandTheme.appLock).frame(width: 18, height: 18)
            }
            Text(name).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            delayMenu
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 18, height: 18)
                    .background(Color.white.opacity(0.1), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(removeHelp)
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private var delayMenu: some View {
        Menu {
            ForEach(AppLockDelay.presets, id: \.stored) { choice in
                Button { setDelay(choice) } label: {
                    if choice == delay { Label(choice.title(site: site), systemImage: "checkmark") } else { Text(choice.title(site: site)) }
                }
            }
            Divider()
            Button("Other…") {
                if let chosen = AppLockDelayPrompt.ask(current: delay, name: name) { setDelay(chosen) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(delay.shortTitle).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 7, weight: .bold))
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(IslandTheme.appLock)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(IslandTheme.appLock.opacity(0.18), in: Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("How soon \(name) asks again after you have been away from it")
    }
}

/// "Other…": asks for a number of minutes in a small dialog.
@MainActor
enum AppLockDelayPrompt {
    static func ask(current: AppLockDelay, name: String) -> AppLockDelay? {
        let alert = NSAlert()
        alert.messageText = "Ask for \(name) again after…"
        alert.informativeText = "How many minutes away from it before it asks for the password again (1 to \(AppLockDelay.longestMinutes))."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.stringValue = String(current.wholeMinutes ?? 1)
        field.alignment = .right
        alert.accessoryView = field
        alert.window.level = IslandWindowLevel.dialog          // above the island, which may be a big card in focus mode
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        guard let minutes = Int(field.stringValue.trimmingCharacters(in: .whitespaces)), minutes >= 1 else { return nil }
        return .minutes(minutes)
    }
}

