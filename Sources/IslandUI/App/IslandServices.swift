import AppKit
import AVFoundation
import Foundation
import IslandCore

/// The long-lived objects behind the island's features. Later features add their controllers here.
@MainActor
public final class IslandServices {
    public let pomodoro: PomodoroController
    public let keepAwake: KeepAwakeViewModel
    public let focus: FocusStatusMonitor
    let clipboard: ClipboardController
    let shelf: ShelfController
    let stats = StatsSampler()
    let mixer = AudioMixerController()
    let launchAtLogin: LaunchAtLoginController
    private let settingsWindow: SettingsWindowController
    let camera: CameraController
    let calendarSource: CalendarEventSource
    let calendar: CalendarController
    let alerts: AlertScheduler
    let lockSounds: LockSoundController
    let tasks: TasksController
    let todoist: TodoistController
    let github: GitHubController
    let update: UpdateController
    let teams: TeamsController
    let browser: BrowserController
    let settings: SettingsStore
    let ambient: AmbientPlayer
    let processTools: ProcessToolsController
    let textTools: TextToolsController
    let tools: ToolsController
    let nowPlaying: NowPlayingController
    let trackpad: TrackpadController
    let appLock: AppLockController
    let widgets: WidgetBoardController
    private let widgetPresenter: WidgetWindowPresenter
    let agents: AgentsController
    /// The voice assistant (double-tap Control), its banner drawn by `RootView` and its keys handled by `IslandPanelController`.
    /// It opens the microphone only after a double-tap with voice switched on in Settings (see `makeVoice`).
    let voice: VoiceController
    /// Watches the Control key for `voice`, only while voice is on in Settings (started in `start`, stopped in `willTerminate`).
    let voiceTrigger: VoiceTrigger
    /// Where `voice` writes its prompt files; old ones are swept at launch.
    private let voicePrompts: URL
    let mediaMonitor: MediaActivityMonitor
    let cameraSession: AVCaptureSession
    let cameraPreview: PreviewView
    private var screenshotWatcher: ScreenshotWatcher?

    /// `isTestCopy` is true for a copy started with its own data folder (`--support-dir`): its Agents then edit a settings file
    /// inside that folder, never Claude Code's real one.
    public init(
        model: IslandModel, supportDirectory: URL, isTestCopy: Bool, fastPomodoro: Bool = false, updateFeedURL: URL? = nil,
        relaunchArguments: [String] = []
    ) {
        pomodoro = PomodoroController(model: model, minutesAreSeconds: fastPomodoro)

        let keepAwakeController = KeepAwakeController(
            runner: ProcessCommandRunner(),
            stateStore: FileStore<KeepAwakeState?>(
                url: supportDirectory.appendingPathComponent("keep-awake.json"), defaultValue: nil))
        keepAwake = KeepAwakeViewModel(model: model, controller: keepAwakeController, installer: SystemPermissionInstaller())
        focus = FocusStatusMonitor(model: model)

        let clipboardHistory = ClipboardHistory(
            store: FileStore(url: supportDirectory.appendingPathComponent("clipboard.json"), defaultValue: []))
        clipboard = ClipboardController(
            history: clipboardHistory,
            imagesDirectory: supportDirectory.appendingPathComponent("clipboard-images", isDirectory: true),
            ocr: { await OCRService().recognizeText(in: $0) },
            quickOCR: { await OCRService(attempts: [.fast]).recognizeText(in: $0) })

        shelf = ShelfController(
            store: ShelfStore(store: FileStore(url: supportDirectory.appendingPathComponent("shelf.json"), defaultValue: [])),
            model: model)

        let login = LaunchAtLoginController(settings: model.settings, service: SystemLoginItem())
        launchAtLogin = login
        // Updates: the version is the running app's own (the built app says it in its Info.plist), and the address GitHub's
        // newest release is asked at can be changed with `--update-feed` to try the updater without publishing anything.
        let runningVersion = AppVersion(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") ?? AppVersion(islandVersion)!
        let updater = UpdateController(
            feed: GitHubUpdateFeed(url: updateFeedURL ?? GitHubUpdateFeed.defaultURL),
            installer: AppUpdateInstaller(currentVersion: runningVersion, allowAnyHost: updateFeedURL != nil),
            settings: model.settings, currentVersion: runningVersion, relaunchArguments: relaunchArguments)
        update = updater
        settingsWindow = SettingsWindowController(settings: model.settings, launchAtLogin: login, keepAwake: keepAwake, update: updater)

        let capture = SystemCameraCapture()
        camera = CameraController(authorizer: SystemCameraAuthorizer(), capture: capture)
        cameraSession = capture.session
        cameraPreview = PreviewView(session: capture.session)

        calendarSource = EventKitSource()
        calendar = CalendarController(source: calendarSource)
        // A calendar alert waits while an agent's banner or a voice session's banner is up (the agent waits for an answer, and the
        // voice banner has buttons and a countdown; theirs go first). A voice notice does not make it wait: it shows over it.
        let alertScheduler = AlertScheduler(
            source: calendarSource, model: model, isAgentBannerShowing: IslandServices.alertWaits(for: model))
        alerts = alertScheduler
        lockSounds = LockSoundController(settings: model.settings)
        ambient = AmbientPlayer(settings: model.settings)
        processTools = ProcessToolsController()
        textTools = TextToolsController()
        tools = ToolsController()
        nowPlaying = NowPlayingController()
        mediaMonitor = MediaActivityMonitor(player: nowPlaying, model: model)
        trackpad = TrackpadController(settings: model.settings, seeker: nowPlaying, runner: SystemActionRunner(nowPlaying: nowPlaying))
        // Logins and tokens: files in Island's own data folder, readable only by this user (see `FileTokenStore` for why not the
        // Keychain). A copy started with its own data folder (`--support-dir`) therefore has its own, empty, set.
        let secrets = supportDirectory.appendingPathComponent("secrets", isDirectory: true)
        todoist = TodoistController(tokens: FileTokenStore(directory: secrets, service: "todoist"))
        github = GitHubController(tokens: FileTokenStore(directory: secrets, service: "github"))
        // App lock keeps only a salted hash of its password, in the same private folder.
        appLock = AppLockController(
            settings: model.settings, passwords: FileAppLockPasswordStore(tokens: FileTokenStore(directory: secrets, service: "app-lock")),
            authenticator: SystemLockAuthenticator(), workspace: SystemAppLockWorkspace(), presenter: LockOverlay())
        // Agents: Claude Code's hooks reach Island through a private socket in the data folder. Claude Code's settings file is
        // only written when the person presses Connect; a test copy gets a settings file of its own instead of the real one.
        let socketURL = supportDirectory.appendingPathComponent("agents", isDirectory: true).appendingPathComponent("s", isDirectory: false)
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let agentsController = AgentsController(
            model: model, server: AgentSocketServer(socketURL: socketURL),
            settingsFile: ClaudeSettingsLocation.settingsURL(
                environment: ProcessInfo.processInfo.environment, supportDirectory: supportDirectory, isTestCopy: isTestCopy),
            helperPath: AgentHelperLocator.helperPath(executableDirectory: executable.deletingLastPathComponent()),
            socketPath: socketURL.path, apps: SystemAgentAppSwitcher(),
            playAttentionSound: { NSSound(named: "Ping")?.play() })
        agents = agentsController
        let voiceController = IslandServices.makeVoice(
            model: model, supportDirectory: supportDirectory, agents: agentsController,
            listener: SystemSpeechListener(), opener: SystemAppOpener(), iterm: SystemITermLauncher())
        voice = voiceController
        voicePrompts = IslandServices.voicePromptDirectory(in: supportDirectory)
        // Making the monitor installs nothing; it is started from `start()`, and only while voice is on.
        voiceTrigger = VoiceTrigger(settings: model.settings, voice: voiceController,
                                    makeSource: { ControlKeyMonitor(onDoubleTap: $0) })
        teams = TeamsController(
            sessions: FileTokenStore(directory: secrets, service: "teams"), config: FileTokenStore(directory: secrets, service: "teams-app"))
        browser = BrowserController(
            store: FileStore(url: supportDirectory.appendingPathComponent("browser.json"), defaultValue: BrowserState()),
            adBlocker: BrowserAdBlocker())
        settings = model.settings
        tasks = TasksController(
            store: TaskStore(store: FileStore(url: supportDirectory.appendingPathComponent("tasks.json"), defaultValue: [])))
        // The widget board: cards over the lock screen (off until switched on in the Tools tab).
        widgetPresenter = WidgetWindowPresenter()
        widgets = WidgetBoardController(
            settings: model.settings, nowPlaying: nowPlaying, pomodoro: pomodoro, tasks: tasks, stats: stats, keepAwake: keepAwake, calendar: calendarSource,
            presenter: widgetPresenter)
        // A pull request clicked in a Teams message opens for review in the GitHub tab.
        teams.openPullRequest = { [weak model, weak github] link in
            guard let model, let github else { return }
            Task { @MainActor in await IslandServices.openPullRequestInGitHubTab(link, model: model, github: github) }
        }
        // Allowing calendar access in the Calendar tab starts the alerts at once, no relaunch needed.
        calendar.onAuthorized = { [weak alertScheduler] in alertScheduler?.start() }
    }

    /// Shows the GitHub tab and opens a pull request link there for review. GitHub is started first: its saved token is only
    /// read when its tab is first used, and the tab may not have been opened yet this time. With the GitHub tab switched off
    /// in Settings there is nowhere in the island to review it, so the link opens in the default browser instead.
    static func openPullRequestInGitHubTab(
        _ link: String, model: IslandModel, github: GitHubController,
        openInBrowser: (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) async {
        guard model.isShown(.github) else {
            if let url = URL(string: link) { openInBrowser(url) }
            return
        }
        model.selectedTab = .github
        await github.start()
        _ = await github.openPullRequest(link: link)
    }

    /// The voice assistant over these ports, made but not started: the ports' initialisers only store what they need, and the
    /// controller touches the microphone, apps or iTerm only after a double-tap with voice switched on in Settings. Prompt
    /// files for Claude go in a folder of their own inside Island's data folder (`ClaudeLaunchPlan` keeps it private).
    static func makeVoice(
        model: IslandModel, supportDirectory: URL, agents: AgentsController,
        listener: SpeechListening, opener: AppOpening, iterm: ITermLaunching
    ) -> VoiceController {
        VoiceController(model: model, listener: listener, opener: opener, iterm: iterm,
                        promptDirectory: voicePromptDirectory(in: supportDirectory),
                        agentsConnected: voiceAgentsConnected(agents))
    }

    /// What makes a calendar alert wait before it shows: an agent's banner, or the voice banner of a session (not a notice).
    static func alertWaits(for model: IslandModel) -> () -> Bool {
        { [weak model] in model.map { $0.agentBanner != nil || $0.voiceSessionShows } ?? false }
    }

    /// Where the voice assistant writes the prompt file a new Claude session reads (and removes).
    nonisolated static func voicePromptDirectory(in supportDirectory: URL) -> URL {
        supportDirectory.appendingPathComponent("voice", isDirectory: true).appendingPathComponent("prompts", isDirectory: true)
    }

    /// Whether Claude Code is connected to Island: the Agents tab's own state (`AgentsController.connection`, which its Connect
    /// button shows), read each time it is asked, so a Connect made since launch counts.
    static func voiceAgentsConnected(_ agents: AgentsController) -> () -> Bool {
        { [weak agents] in agents?.connection == .connected }
    }

    func showSettings() {
        settingsWindow.show()
    }

    /// Called once at launch.
    public func start() {
        launchAtLogin.syncWithSystem()
        keepAwake.launch()
        focus.requestAndStart()
        clipboard.start()
        lockSounds.start()
        mediaMonitor.start()
        trackpad.start()
        appLock.start()
        widgets.start()
        agents.start()
        // Spoken words left in a prompt file by a crash or a forced quit go before anything new is written there.
        VoicePromptSweep.removeStale(in: voicePrompts)
        voiceTrigger.start()
        update.startAutomaticChecks()
        startScreenshotWatcher()
    }

    /// Watches the folder macOS saves screenshots to, and puts new ones on the shelf.
    private func startScreenshotWatcher() {
        let folder = ScreenshotLocation.resolve(
            defaultsValue: UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"),
            home: FileManager.default.homeDirectoryForCurrentUser)
        let watcher = ScreenshotWatcher(folder: folder) { [weak shelf] url in
            Task { @MainActor in shelf?.handleScreenshot(url) }
        }
        watcher.start()
        screenshotWatcher = watcher
    }

    /// Called when Island quits normally.
    public func willTerminate() {
        mixer.shutdown()   // every app plays at full volume again
        trackpad.shutdown()   // and the pointer follows the trackpad again
        appLock.shutdown()    // and no cover is left over any app
        widgets.shutdown()    // and no card is left over the lock screen
        widgetPresenter.shutdown()
        agents.shutdown()     // and every waiting Claude Code hook falls back to its own prompt
        voiceTrigger.shutdown()   // and the Control key is no longer watched
        voice.shutdown()      // and the microphone is off, with no prompt file left behind
        keepAwake.willTerminate()
    }
}
