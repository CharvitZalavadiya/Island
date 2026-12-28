# Voice assistant Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Double-tap Control, speak, and Island either does a simple thing instantly (open an app or site, search a site) or opens a visible iTerm window running `claude` with the spoken words as the first prompt.

**Architecture:** Pure logic (tap detection, command routing, launch-command building) lives in `IslandCore` and is unit tested. A `VoiceController` (`@Observable @MainActor`, in `IslandUI/Voice`) drives the states listening, confirming, working, done and failed through small protocols (speech, app opener, iTerm launcher) that have fakes in tests. The island shows a voice banner like the Agents banner: `IslandModel.voice` is shown by `RootView` and sized and click-handled by `IslandPanelController`.

**Tech Stack:** Swift 6 tools in Swift 5 mode, SwiftUI + AppKit, Speech and AVFoundation (on-device recognition), AppleScript through `/usr/bin/osascript`, Swift Testing (`@Test`, `#expect`). macOS 14.2 minimum.

**Spec:** `docs/superpowers/specs/2026-12-01-voice-assistant-design.md`

## Global Constraints

- Nothing is committed or pushed by any task: the person said "do not commit till I say". Skip every commit step; leave the tree dirty. Do not bump the version or edit `CHANGELOG.md` (the person decides; see Task 10).
- Do not run `scripts/build-app.sh` without the person's go-ahead. Verify with `swift build` and `swift test`.
- Do not touch `~/.claude/settings.json`.
- Minimum macOS 14.2; CI is macOS 15 with no microphone and no iTerm: nothing in a test may need hardware, a permission prompt or iTerm. Tests that read pictures follow `Tests/IslandUITests/RenderLevels.swift`.
- On-device speech only (`requiresOnDeviceRecognition = true`); no audio is stored; the microphone is on only while the island shows "listening".
- Spoken text is untrusted: it is never joined into a shell or AppleScript string. It reaches Claude through a private temporary file the command reads (`ClaudeLaunchPlan`) and iTerm gets the command as an `osascript` argument.
- Control is only listened to, never swallowed. A tap is Control down then up with no other key or modifier between.
- Timings (spec "Calls I made"): tap gap about 0.4 s, check step 3 s, silence 1.5 s, listening at most 60 s. Off by default.
- A step is shown done only after it really succeeded; a failure names the step and stops.
- iTerm only (bundle id `com.googlecode.iterm2`); no Terminal.app.
- New files follow the codebase style: doc comments that say why, `@MainActor` on UI controllers, injectable clocks and ports, fakes in tests.

## Review Focus

- Control held for Ctrl+C, Ctrl+click or with Shift/Option/Command never counts as a tap (Task 2).
- "Open iTerm and start a new claude session then check Jira" (a long chain starting with "open") goes to Claude, never opens iTerm alone (Task 3).
- Quotes, backticks, `$(...)`, `;`, newlines, a leading `-` and non-ASCII text arrive in Claude's prompt unchanged, and the prompt file is gone afterwards (Task 4).
- Every way out of listening (send, cancel, silence, 60 s, error, quit) stops the microphone, and nothing runs before the check step ends (Task 7).
- A second double-tap while confirming or working does not start a second session or leak the first (Task 7).
- A banner never says "Opened" or "Prompt sent" for something that failed; permission denied for microphone, speech or iTerm automation each show their own message (Tasks 7, 8).
- Return and Esc during the check step reach Island only, and focus returns to the previous app afterwards (Task 9).
- The voice banner never opens the full island on hover and never lets a calendar alert cover it (Task 6, 9).
- An old `settings.json` without the new keys still loads with voice off (Task 5).

---

### Task 1: Spike, checks that decide later tasks (no product code)

**Files:**
- Modify: `docs/superpowers/specs/2026-12-01-voice-assistant-design.md` (append a "Spike results" section)
- Scratch only: write any script in the session scratchpad, never in the repo.

**Interfaces:**
- Produces: facts Tasks 4 and 8 rely on: (a) the exact `osascript` call that opens an iTerm window and types a command into it; (b) that `claude "<prompt>"` starts an interactive session with that prompt, and what happens with a leading `-` and in a folder Claude has not seen; (c) which speech locales support on-device recognition on this Mac.

- [ ] **Step 1:** Run `SFSpeechRecognizer.supportedLocales()` filtered by `supportsOnDeviceRecognition` in a scratch Swift script; record the list, and whether `en-US`, `en-IN`, `hi-IN` are in it.
- [ ] **Step 2:** In a scratch script, run `osascript` with an `on run argv` handler that does `tell application "iTerm"`, `activate`, `create window with default profile`, `tell current session of w to write text (item 1 of argv)` and returns `count of windows`; pass the command as an argument after the `-e` lines. Use a harmless command (`echo island-spike`). Record whether the first run triggers the Automation prompt, and that the window shows the output.
- [ ] **Step 3:** In a scratch folder, check what `claude -- "hello"` and `claude "hello"` do with a prompt that starts with `-` (use a stub `claude` script first; then, only with the person's okay, one real run) and whether a first run in a new folder shows a trust prompt before using the prompt. Record the result.
- [ ] **Step 4:** Append the results to the spec under "Spike results", plainly, including anything that contradicts the design; stop and tell the person if (c) shows none of their languages work on-device.

---

### Task 2: `ControlTapDetector` (core)

**Files:**
- Create: `Sources/IslandCore/Voice/ControlTapDetector.swift`
- Test: `Tests/IslandCoreTests/ControlTapDetectorTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public struct ControlTapDetector {
      public enum Input: Equatable, Sendable { case controlDown, controlUp, otherKey }
      public init(maxGap: TimeInterval = 0.4, maxPress: TimeInterval = 0.3)
      /// True when this input completes the second tap of a double tap (the detector then starts afresh).
      public mutating func handle(_ input: Input, at time: TimeInterval) -> Bool
  }
  ```
  `otherKey` means any key, or any modifier other than Control alone (the caller maps Ctrl+Shift etc. to it).

- [ ] **Step 1: Write failing tests** named: `twoQuickTapsMakeADoubleTap`, `aSingleTapDoesNothing`, `aSlowSecondTapStartsOverInsteadOfCounting`, `holdingControlLongerThanMaxPressIsNotATap` (down at 0, up at 0.5, then a quick tap pair still needs two fresh taps), `anotherKeyBetweenDownAndUpCancelsTheTap` (Ctrl+C: down, otherKey, up, then down/up is only a first tap), `anotherKeyBetweenTapsResetsTheCount`, `threeQuickTapsGiveOneDoubleTapThenStartOver` (taps at 0, 0.2, 0.4: true on the second only; the third alone is a first tap), `aRepeatedControlDownWithoutUpIsIgnored`. Each calls `handle` with explicit times and `#expect`s the Bool.
- [ ] **Step 2:** Run `swift test --filter ControlTapDetectorTests`; expect FAIL (type missing).
- [ ] **Step 3:** Implement the struct per the signature: remember when the current press began and when the last complete tap ended; a tap completes on `controlUp` if the press lasted at most `maxPress` and no `otherKey` came since its down; the second tap counts only if its up is within `maxGap` of the first's up.
- [ ] **Step 4:** Run the tests; expect PASS.

---

### Task 3: `VoiceCommandRouter` (core)

**Files:**
- Create: `Sources/IslandCore/Voice/VoiceCommandRouter.swift`
- Test: `Tests/IslandCoreTests/VoiceCommandRouterTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public enum VoiceCommand: Equatable, Sendable {
      /// "open youtube": try an installed app called `name`; if none, open `site` (nil: the router does not know a site).
      case open(name: String, site: URL?)
      case search(site: String, query: String, url: URL)
      case askClaude(text: String)
  }
  public enum VoiceCommandRouter {
      public static func route(_ transcript: String) -> VoiceCommand
  }
  ```
  `askClaude(text:)` carries the transcript trimmed, otherwise unchanged. Known sites (minimum): YouTube, Google, Gmail, GitHub, Google Calendar, Google Drive, Google Maps, LinkedIn, Netflix, Wikipedia; search templates for YouTube, Google, GitHub, Wikipedia, Google Maps (query percent-encoded with `URLComponents`).

- [ ] **Step 1: Write failing tests**: `openAnAppName` ("open Safari" → `.open("safari", nil)`... name keeps the spoken case-insensitive text trimmed, assert `.name.lowercased()`), `openAKnownSiteCarriesItsAddress` ("open youtube" → site `https://www.youtube.com`), `openASpokenAddress` ("open github dot com" → site `https://github.com`), `launchAndStartCountAsOpen`, `leadingPoliteWordsAreIgnored` ("please open safari", "hey island open safari"), `searchASite` ("search youtube for lo-fi beats" and "search for lo-fi beats on youtube" → `.search(site: "youtube", query: "lo-fi beats", url …search_query=lo-fi%20beats)`), `aLongChainStartingWithOpenGoesToClaude` ("open iterm and create a new claude session then check jira" → `.askClaude`), `anythingElseGoesToClaude` ("schedule a meet with Rahul at 5pm tomorrow", "what's the weather", empty after trim is `.askClaude("")`), `openWithMoreThanThreeWordsGoesToClaude`, `unicodeAndPunctuationSurvive` (text returned unchanged for `askClaude`).
- [ ] **Step 2:** Run `swift test --filter VoiceCommandRouterTests`; expect FAIL.
- [ ] **Step 3:** Implement `route`: lowercase a working copy, strip trailing `.?!`, strip leading polite or wake words (`please`, `hey island`, `can you`, `could you`); the open pattern applies only when the rest after the verb (`open`, `launch`, `start`) has 1 to 3 words and none of `and`, `then`, `,`; spoken addresses turn " dot " into "." and drop spaces and are accepted only as `label(.label)+` with an alphabetic top-level part of 2 or more letters; the search patterns are `search <site> for <q>` and `search for <q> on|in <site>`, only for sites with a template.
- [ ] **Step 4:** Run the tests; expect PASS.

---

### Task 4: `ClaudeLaunchPlan` (core)

**Files:**
- Create: `Sources/IslandCore/Voice/ClaudeLaunchPlan.swift`
- Test: `Tests/IslandCoreTests/ClaudeLaunchPlanTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public struct ClaudeLaunchPlan: Equatable, Sendable {
      public let promptFile: URL
      /// One line for a shell: reads the prompt file, removes it, goes to the folder, runs `claude` with the prompt as its argument.
      public let shellCommand: String
      public static func make(prompt: String, folder: URL?, claudeCommand: String = "claude",
                              promptDirectory: URL, fileName: String = UUID().uuidString) throws -> ClaudeLaunchPlan
  }
  ```
  `make` creates `promptDirectory` with mode 0700 if needed, writes the prompt to `promptDirectory/fileName` with mode 0600, and builds `shellCommand` as `p=$(cat '<file>'); rm -f '<file>'; cd '<folder>' && <claudeCommand> "$p"` (the `cd` part omitted when `folder` is nil). Single quotes inside paths are escaped as `'\''`. A prompt that starts with `-` gets one space in front so it cannot be read as an option.

- [ ] **Step 1: Write failing tests**: `theFileIsPrivateAndHoldsTheExactText` (mode 0600, directory 0700), `hostileTextArrivesUnchanged` (a stub executable named `claude` in a temp folder writes `printf '%s' "$1"` to an output file; run `/bin/sh -c plan.shellCommand` with `PATH` set to that folder; for each of `it's "quoted"`, `` `touch /tmp/x` ``, `$(touch /tmp/x)`, `a; rm -rf /nonexistent`, `line1\nline2`, `ünïcödé 你好`, assert the output file equals the text and `/tmp/x` was never created), `aLeadingDashIsNotAnOption` (stub records `$1`; expect it not to start with `-`), `thePromptFileIsRemovedAfterTheCommandRuns`, `theFileIsRemovedEvenWhenTheFolderDoesNotExist`, `aFolderWithQuotesAndSpacesWorks`.
- [ ] **Step 2:** Run `swift test --filter ClaudeLaunchPlanTests`; expect FAIL.
- [ ] **Step 3:** Implement `make` per the description; trim only trailing newlines of the prompt written (the spoken text has none that matter).
- [ ] **Step 4:** Run the tests; expect PASS.

---

### Task 5: Settings fields

**Files:**
- Modify: `Sources/IslandCore/Settings/Settings.swift`
- Test: `Tests/IslandCoreTests/SettingsCompatibilityTests.swift`

**Interfaces:**
- Produces on `Settings`: `public var voiceEnabled = false` and `public var voiceFolder = ""` (a folder path; empty means none chosen yet), both in `CodingKeys` and decoded with `decodeIfPresent`.

- [ ] **Step 1: Write failing tests** in the existing file: `voiceIsOffAndHasNoFolderInAnOldSettingsFile` (the `version1File` JSON gives `voiceEnabled == false`, `voiceFolder == ""`), `voiceSettingsRoundTrip`.
- [ ] **Step 2:** Run `swift test --filter SettingsCompatibilityTests`; expect FAIL to compile.
- [ ] **Step 3:** Add the two properties, the coding keys and the decode lines next to `appLockTouchID`.
- [ ] **Step 4:** Run `swift test --filter "SettingsCompatibilityTests|SettingsStoreTests"`; expect PASS.

---

### Task 6: Voice state on the model, banner size, panel rules

**Files:**
- Create: `Sources/IslandCore/Voice/VoiceCard.swift`
- Modify: `Sources/IslandUI/App/IslandModel.swift`, `Sources/IslandCore/Notch/NotchGeometry.swift`, `Sources/IslandUI/Shell/IslandPanelController.swift`, `Sources/IslandUI/App/IslandServices.swift` (the `AlertScheduler` closure)
- Test: `Tests/IslandCoreTests/NotchGeometryTests.swift`, `Tests/IslandUITests/IslandModelTests.swift`, a new `Tests/IslandUITests/VoicePanelRulesTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public enum VoicePhase: Equatable, Sendable { case listening, confirming, working, done, failed }
  public struct VoiceStep: Equatable, Identifiable, Sendable {
      public enum State: Equatable, Sendable { case running, done, failed }
      public var id: String        // stable key, e.g. "heard", "iterm", "claude", "prompt"
      public var title: String     // "Opening iTerm"
      public var state: State
  }
  public struct VoiceCard: Equatable, Sendable {
      public var phase: VoicePhase
      public var transcript: String
      public var steps: [VoiceStep]
      public var secondsLeft: Int?   // the check step's countdown
      public var message: String?    // the failure or result line
  }
  // IslandModel:
  public private(set) var voice: VoiceCard?
  public func showVoice(_ card: VoiceCard)
  public func dismissVoice()
  // NotchGeometry:
  public static func voiceBannerSize(for card: VoiceCard) -> CGSize   // listening 380x104; confirming 440x150; working/done/failed 440 wide, 104 plus 22 per step beyond the first, capped at 240
  ```
  `IslandPanelController` gets `nonisolated static func shouldInterceptMouse(mode:isFocusView:hasAgentBanner:)` and `hoverMayOpen` and `clickAction` called with `hasAgentBanner: model.agentBanner != nil || model.voice != nil` (the voice banner owns the pointer exactly as an agent banner does, so no signature changes). `updateFrame` shows `voiceBannerSize` first when `model.voice != nil`, before the agent banner; `observeModel` also reads `model.voice`; `AlertScheduler`'s `isAgentBannerShowing` closure also returns true while `model.voice != nil`.

- [ ] **Step 1: Write failing tests**: in `IslandModelTests` `showVoiceThenDismissVoice`; in `NotchGeometryTests` `voiceBannerSizesGrowWithStepsAndStayCapped`; in `VoicePanelRulesTests` `aVoiceBannerLetsClicksReachItsButtonsAndHoverDoesNotOpenTheIsland` (call the three statics with `hasAgentBanner: true` and assert the existing meanings: no interception, no hover opening, `.nothing` click).
- [ ] **Step 2:** Run `swift test --filter "NotchGeometryTests|IslandModelTests|VoicePanelRulesTests"`; expect FAIL to compile.
- [ ] **Step 3:** Add `VoiceCard.swift`; add the model property and two methods next to `agentBanner`; add `voiceBannerSize`; thread `model.voice` into `updateFrame`, `observeModel`, the intercept/hover/click calls, and the `AlertScheduler` closure in `IslandServices`.
- [ ] **Step 4:** Run the same tests plus the whole existing `AlertSchedulerTests`; expect PASS.

---

### Task 7: Ports and `VoiceController`

**Files:**
- Create: `Sources/IslandUI/Voice/VoicePorts.swift`, `Sources/IslandUI/Voice/VoiceController.swift`
- Test: `Tests/IslandUITests/VoiceControllerTests.swift` (with its own fakes)

**Interfaces:**
- Consumes: `VoiceCommandRouter`, `ClaudeLaunchPlan`, `VoiceCard`, `IslandModel.showVoice/dismissVoice`, `Settings.voiceEnabled/voiceFolder`.
- Produces:
  ```swift
  enum SpeechEvent: Equatable { case partial(String), final(String), silence, failed(VoiceFailure) }
  enum VoiceFailure: Error, Equatable { case microphoneDenied, speechDenied, onDeviceUnavailable, nothingHeard,
                                          itermMissing, automationDenied, noFolder, failed(String) }
  @MainActor protocol SpeechListening: AnyObject {
      func start(onEvent: @escaping @MainActor (SpeechEvent) -> Void)
      func stop()                      // idempotent; the microphone is off when it returns
  }
  @MainActor protocol AppOpening: AnyObject {
      func openApp(named: String) -> Bool        // false when no installed app matches
      func openURL(_ url: URL) -> Bool
      var defaultBrowserName: String? { get }
  }
  @MainActor protocol ITermLaunching: AnyObject {
      var isInstalled: Bool { get }
      func run(command: String) async throws     // opens a window and types the command; throws VoiceFailure
      func waitUntilConsumed(file: URL, timeout: TimeInterval) async -> Bool
  }
  @Observable @MainActor final class VoiceController {
      init(model: IslandModel, listener: SpeechListening, opener: AppOpening, iterm: ITermLaunching,
           promptDirectory: URL, agentsConnected: @escaping () -> Bool,
           schedule: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void)
      var isBusy: Bool { get }
      func doubleTapped()   // idle starts listening; listening stops and goes to confirming; other phases ignore it
      func send()           // from confirming: runs the command; ignored otherwise
      func cancel()         // from listening or confirming: stops everything, clears the banner
      func shutdown()       // app quit: stops the microphone, clears the banner
  }
  ```
  `schedule(delay, action)` returns a cancel closure (same idea as `AgentsController`'s injectable timers; read it for style). The controller uses it for the 1.5 s silence, 60 s cap, 3 s countdown (one tick per second), and for dismissing done and failed banners (about 6 s).

- [ ] **Step 1: Write failing tests** with fake listener (records `startCount`, `stopCount`, lets the test push events), fake opener, fake iTerm, a manual scheduler, and a temp `promptDirectory`: `doubleTapStartsListeningAndShowsTheBanner`, `partialTextShowsLive`, `silenceAfterTextMovesToConfirmingWithACountdown`, `nothingRunsBeforeTheCountdownEnds` (opener and iTerm fakes untouched after `final`), `theCountdownEndingSends`, `sendNowSendsImmediately`, `cancelStopsTheMicrophoneAndRunsNothing`, `sixtySecondsStopsListening`, `everyExitStopsTheMicrophone` (parameterised: send, cancel, silence, cap, listener failure, shutdown; `stopCount >= 1` and the listener is not running), `aSecondDoubleTapWhileConfirmingOrWorkingIsIgnored`, `aSimpleOpenRunsTheQuickLaneAndSaysWhatItDid` ("open safari" with `openApp` true: steps end `done`, message "Opened safari", iTerm never used), `openFallsBackToTheSiteAndNamesTheBrowser`, `openOfAnUnknownNameGoesToClaude`, `searchOpensTheSearchUrl`, `anythingElseOpensItermThenWaitsForThePromptThenSaysSent` (steps "heard", "iterm", "claude", "prompt" in that order; "Prompt sent" only after `waitUntilConsumed` returns true), `ifItermIsNotInstalledItSaysSoAndRunsNothing`, `ifTheLaunchFailsTheFailingStepIsNamedAndTheRestDoNotRun`, `ifThePromptIsNotConsumedItIsRemovedAndReportedNotSent`, `noFolderChosenAsksForOneAndRunsNothing`, `voiceDisabledInSettingsIgnoresDoubleTaps`, `permissionFailuresShowTheirOwnMessage` (microphoneDenied, speechDenied, onDeviceUnavailable, nothingHeard each a different `message`), `doneAndFailedBannersClearThemselves`, `theFirstClaudeSessionOfALaunchMentionsConnectWhenAgentsAreNotConnected` (the "Prompt sent" message adds "Connect Claude Code in the Agents tab to see its approvals here." once per launch, only while `agentsConnected()` is false, and the session still starts).
- [ ] **Step 2:** Run `swift test --filter VoiceControllerTests`; expect FAIL to compile.
- [ ] **Step 3:** Implement the ports and the controller as a small state machine over `VoicePhase`: every phase change goes through one `setCard` that updates `model.voice`; `cleanup()` stops the listener and cancels all scheduled actions and is called on every exit; the Claude lane builds `ClaudeLaunchPlan` (folder from settings, `noFolder` when empty), runs `iterm.run`, then `waitUntilConsumed(file:timeout: 10)`, removing the prompt file itself if it was not consumed. User-facing wording: the steps' titles are "Heard it", "Opening iTerm", "Starting Claude", "Prompt sent".
- [ ] **Step 4:** Run the tests; expect PASS. Also run `swift build`.

---

### Task 8: System implementations

**Files:**
- Create: `Sources/IslandUI/Voice/SystemSpeechListener.swift`, `Sources/IslandUI/Voice/SystemAppOpener.swift`, `Sources/IslandUI/Voice/SystemITermLauncher.swift`, `Sources/IslandUI/Voice/ControlKeyMonitor.swift`, `Sources/IslandCore/Voice/VoiceKeyAction.swift`
- Test: `Tests/IslandCoreTests/VoiceKeyActionTests.swift`, `Tests/IslandUITests/SystemAppOpenerTests.swift`, `Tests/IslandUITests/SystemITermLauncherTests.swift`

**Interfaces:**
- Consumes: the ports from Task 7 and `ControlTapDetector`.
- Produces:
  ```swift
  public enum VoiceKeyAction: Equatable, Sendable { case send, cancel }
  public enum VoiceKeys { public static func action(forKeyCode: UInt16) -> VoiceKeyAction? }  // 36 and 76 (Return, Enter) send; 53 (Esc) cancels
  @MainActor final class SystemSpeechListener: SpeechListening   // SFSpeechRecognizer, on-device only, AVAudioEngine
  @MainActor final class SystemAppOpener: AppOpening
  @MainActor final class SystemITermLauncher: ITermLaunching
  @MainActor final class ControlKeyMonitor {
      init(onDoubleTap: @escaping @MainActor () -> Void)
      func start() -> Bool       // false when macOS has not given Input Monitoring permission (it then asks once)
      func stop()
  }
  ```
- Behaviour pinned by the spec: `SystemSpeechListener` sets `requiresOnDeviceRecognition = true` and reports `.onDeviceUnavailable` when `supportsOnDeviceRecognition` is false, `.microphoneDenied`/`.speechDenied` from the two authorisations, `.silence` after 1.5 s without new text and `.final(text)` with the last text, and turns the engine off and removes its tap in `stop()`. `SystemAppOpener.openApp(named:)` looks in `/Applications`, `/System/Applications`, `/System/Applications/Utilities` and `~/Applications` for a `.app` whose name equals the spoken name ignoring case and spaces (exact match first, then prefix), opens it with `NSWorkspace`, and returns false when none matches. `SystemITermLauncher.run(command:)` uses the exact `osascript` call proven in Task 1, passing the command as an argument (never inside the script text), checks the exit status and that the window count it returns is at least 1, maps "not allowed to send Apple events" to `.automationDenied`, and `isInstalled` is `NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.googlecode.iterm2") != nil`; `waitUntilConsumed` polls for the prompt file's absence every 0.2 s. `ControlKeyMonitor` installs global and local `flagsChanged` and `keyDown` monitors and maps: flags equal to exactly Control → `controlDown`/`controlUp` as it appears and disappears; any other flag change or any key → `otherKey`; it checks `CGPreflightListenEventAccess()` and calls `CGRequestListenEventAccess()` once if not granted.

- [ ] **Step 1: Write failing tests**: `VoiceKeyActionTests.returnAndEnterSendEscapeCancelsNothingElseDoes`; `SystemAppOpenerTests` run `openApp` against a temp folder that holds fake `.app` directories through an internal initializer `SystemAppOpener(searchFolders:open:)` taking a closure instead of `NSWorkspace`: `matchesIgnoringCaseAndSpaces`, `exactBeatsPrefix`, `noMatchReturnsFalseAndOpensNothing`; `SystemITermLauncherTests` use an internal initializer taking a `runOSAScript: ([String]) async throws -> (status: Int32, output: String, error: String)` closure: `passesTheCommandAsAnArgumentNotInTheScript` (the script text arguments never contain the command; the last argument equals it), `nonZeroStatusIsAFailure`, `anAutomationErrorMapsToAutomationDenied`, `zeroWindowsIsAFailure`, `waitUntilConsumedReturnsTrueWhenTheFileGoesAndFalseOnTimeout`.
- [ ] **Step 2:** Run `swift test --filter "VoiceKeyActionTests|SystemAppOpenerTests|SystemITermLauncherTests"`; expect FAIL to compile.
- [ ] **Step 3:** Implement the five files as described; keep every system call behind the closures the tests inject; `SystemSpeechListener` and `ControlKeyMonitor` have no unit tests (hardware and permissions) and are covered by the manual checklist in Task 10.
- [ ] **Step 4:** Run the tests; expect PASS; run `swift build`.

---

### Task 9: The voice banner and the panel's key handling

**Files:**
- Create: `Sources/IslandUI/Voice/VoiceBanner.swift`
- Modify: `Sources/IslandUI/Shell/RootView.swift`, `Sources/IslandUI/Shell/IslandPanelController.swift`
- Test: `Tests/IslandUITests/VoiceBannerTests.swift`

**Interfaces:**
- Consumes: `VoiceCard`, `VoiceController.send/cancel`, `VoiceKeys.action(forKeyCode:)`.
- Produces: `struct VoiceBanner: View { let card: VoiceCard; let onSend: () -> Void; let onCancel: () -> Void }` drawn for the closed island (under the notch, like `AgentBanner.inClosedIsland`) and over the open island (like `inOpenIsland`). Content: listening shows an animated waveform on the left and the live transcript; confirming shows the transcript, "Send in 3" with a Send and a Cancel button; working, done and failed show the steps list (a spinner, a tick or a red cross per step) and the message line. Text is drawn with the safe-text helpers `AgentText` uses (one line, length-limited) so a long or odd transcript never grows the banner.
- In `IslandPanelController`: when `model.voice?.phase` becomes `.confirming` call `takeKeyboard()`; when it leaves `.confirming` call `giveKeyboardBack()`; at the top of `handleShortcut`, if `model.voice?.phase == .confirming` and `event.window === panel`, map `event.keyCode` with `VoiceKeys.action` and call the controller's `send()`/`cancel()` and report the key consumed. `clickedIsland` must not take the keyboard for a click on the voice banner's buttons beyond what confirming already did. The panel reaches the controller through `services.voice`.

- [ ] **Step 1: Write failing tests** in the offscreen style of `AlertBannerTests` / `AgentBannerTests`: `listeningShowsTheTranscriptAndAWaveform`, `confirmingShowsSendAndCancelAndTheCountdown`, `aClickOnSendAndOnCancelCallsTheRightClosure` (synthetic clicks as in `AgentBannerTests`, including the run-loop turn before the click), `aVeryLongTranscriptNeverMakesTheBannerGrowOrWider` (500 and 5,000 characters, glued run, newlines: card size stays inside `NotchGeometry.voiceBannerSize`), `failedStepsShowARedCrossAndTheMessage`.
- [ ] **Step 2:** Run `swift test --filter VoiceBannerTests`; expect FAIL to compile.
- [ ] **Step 3:** Implement `VoiceBanner`; in `RootView.islandBody` show it in the closed island before the agent banner (`else if let voice = model.voice`), and in `openAlert` before the agent banner; add the confirming-phase key handling and focus hand-over in the panel controller.
- [ ] **Step 4:** Run `swift test --filter "VoiceBannerTests|AgentBannerTests|AlertBannerTests"`; expect PASS (existing banner tests stay green).

---

### Task 10: Wiring, Settings, permissions, docs

**Files:**
- Modify: `Sources/IslandUI/App/IslandServices.swift`, `Sources/IslandUI/Settings/SettingsWindow.swift`, `Packaging/Info.plist`, `Packaging/Island.entitlements`, `docs/manual-checklist.md`, `README.md`
- Test: `Tests/IslandUITests/VoiceWiringTests.swift`

**Interfaces:**
- Produces: `IslandServices.voice: VoiceController` (created in `init` with `agentsConnected` reading the Agents controller's connected state (find the existing property the Agents tab's Connect button uses), started in `start()`, `shutdown()` in `willTerminate()`); the Control monitor is started only while `settings.voiceEnabled` is true and follows the setting live (turning it on in Settings starts it, off stops it and cancels any session). Settings gets a "Voice assistant" section: a toggle "Double-tap Control to talk", a line saying what it needs (Microphone, Speech Recognition, Input Monitoring, and permission to control iTerm), and a "Folder for new Claude sessions" row with the chosen path and a Choose… button (`NSOpenPanel`, directories only) that writes `voiceFolder`. `Info.plist` gets `NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription` and `NSAppleEventsUsageDescription`, each in the plain style of the existing texts ("Island listens only while you see it listening, on this Mac, and never keeps the sound."). `Island.entitlements` gets `com.apple.security.automation.apple-events` (true) beside the existing audio-input entitlement.

- [ ] **Step 1: Write failing tests**: `turningVoiceOnStartsTheControlMonitorAndOffStopsItAndCancelsASession` (using a fake monitor behind a small `ControlTapSource` protocol with `start() -> Bool` and `stop()`; the real `ControlKeyMonitor` conforms), `aMonitorThatCannotStartLeavesVoiceEnabledButTellsThePersonWhy` (a banner with the Input Monitoring message), `chooseFolderWritesVoiceFolder` (the settings binding, not the panel).
- [ ] **Step 2:** Run `swift test --filter VoiceWiringTests`; expect FAIL.
- [ ] **Step 3:** Implement the wiring and the three groups of edits; add a "Voice assistant" section to `docs/manual-checklist.md` listing the hardware checks (speech in the person's languages, the three permission prompts, Control tap not disturbing Ctrl+C or Ctrl+click in other apps, iTerm opens in front and the prompt is typed, the folder is used, Return and Esc during the check step do not reach the app that was in front, a hostile phrase such as "open iterm; rm -rf" arrives only as text) and a short README feature line. Do not edit `CHANGELOG.md` or the version.
- [ ] **Step 4:** Run the full suite: `swift build` then `swift test`; expect all green (the `UpdateInstallerTests` skip is as before). Then stop and report to the person: what was built, that nothing is committed, the manual checklist to run, and that the CHANGELOG entry and a version number (1.6.0 is already on `dev`) are their call.
