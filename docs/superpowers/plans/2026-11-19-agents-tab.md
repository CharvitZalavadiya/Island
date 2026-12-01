# Agents Tab (Claude Code first) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show Claude Code permission requests, questions and "finished" events in the notch, let the person Allow/Deny from there (answer lands in exactly the asking session), and list everything waiting in a new Agents tab.

**Architecture:** Claude Code's hooks (command type, written into its settings only when the person presses Connect) run a tiny helper, `island-hook`, which sends the hook's JSON to Island over a private Unix socket and, for blocking events, waits for Island's answer on that same connection and prints Claude's decision JSON. Island keeps an agent-neutral `AgentInbox` (pure, tested) fed by a `ClaudeCodeAdapter`; an `AgentsController` turns inbox changes into the banner, the tab and the replies. Everything fails open.

**Tech Stack:** Swift 6 tools / language mode v5, macOS 14.2+, SwiftUI + AppKit, POSIX Unix-domain sockets (Dispatch), Swift Testing (`@Test`, `#expect`). No new dependencies.

**Spec:** `docs/superpowers/specs/2026-11-19-agents-tab-design.md` (approved 2026-11-19). Read it first: it holds the reasons.

## Global Constraints

- Agent banners stay about **30 s** (hold while the pointer is over them); calendar alerts keep their **10 s**.
- "Finished" banner: **10 s**, only when that session's app is **not frontmost** and the turn took **at least 20 s**.
- A waiting request lives at most **10 minutes**; Connect writes an explicit hook **timeout of 600** (seconds). A question is a blocking request too, so the same 10 minutes apply to it.
- Socket folder owned by the user, mode **0700**; socket mode **0600**; the connecting process's uid is checked on **every** connection and any other uid is refused.
- An answer is written **only** to the connection that carried its request. Island never decides on its own. **Allow needs a deliberate click**: no default button bound to Return, no keyboard shortcut.
- **Fail open everywhere**: Island not running, socket missing, helper missing, Island quitting or crashing, timeout, garbled message: the agent falls back to its normal terminal prompt. A garbled message never answers anything.
- Command hooks, **not** Claude Code's `type: "http"` hooks.
- Session label: `custom-title`, else `ai-title`, else the folder's name; read only the **tail** of the session file (at most 512 KB), never the whole file.
- Questions (`AskUserQuestion`) **never** get Allow/Deny. It arrives as a blocking `PermissionRequest` carrying the full question and options (`Notification` has no question text and makes no card). A question with exactly ONE question part and no multi-select is `answerable`: its options show as buttons and clicking one answers it (`allow` plus `updatedInput` carrying the answer; exact shape in the spike results). Any other question (several parts, multi-select) shows Open in terminal and the helper exits with no decision.
- Spike facts (`docs/superpowers/specs/2026-11-19-agents-spike-results.md`, Claude Code 2.1.287; the person accepted these on 2026-11-19): `PermissionRequest` has NO `tool_use_id`; a terminal **Yes does NOT end the waiting hook** (the card clears at `PostToolUse`, or `PostToolUseFailure` when the command fails, or `Stop`: an accepted limit, to be documented), a terminal No or Esc ends it (the helper's connection closes); reporting hooks are written with `"async": true`; `Stop` can fire while background agents still run (`background_tasks` non-empty), so such a `Stop` is not a "finished" turn; `claude -p` runs are told apart only by the hook's environment (`CLAUDE_CODE_ENTRYPOINT=sdk-cli`, `CLAUDE_CODE_SESSION_ATTENDED=0`) and are ignored (no cards).
- Island edits Claude Code's settings only when the person presses Connect: back the file up first, mark every entry it adds, Disconnect removes only marked entries, never overwrite a file that does not parse, honour `CLAUDE_CONFIG_DIR`. A test copy (`--support-dir`) writes to a settings file inside its own folder, never to the real `~/.claude/settings.json`.
- Follow existing patterns: `@MainActor @Observable` controllers, protocols + fakes for everything that touches the Mac (see `Sources/IslandUI/AppLock/`), Swift Testing, tests beside the code's module (`Tests/IslandCoreTests`, `Tests/IslandUITests`).
- House rules for the executor: do NOT commit or push unless the person asks (each task ends with a checkpoint instead); do NOT run `scripts/build-app.sh` (it replaces `build/Island.app`) or touch `~/.claude/settings.json` or the running Island without asking.

## Review Focus

Failure modes the spec implies but its tests would not otherwise exercise; each has its test in the named task.

1. Two requests from the SAME session at once (parallel tool calls): each has its own card; answering one never answers or clears the other. (Tasks 3, 7)
2. A payload from a newer Claude Code (unknown event, missing or extra fields, a multi-megabyte message) is ignored, never crashes, never answers. (Tasks 1, 4)
3. Island restarts with a stale socket file, or a second Island is started on the same data folder: a stale file is replaced only when nothing listens on it; a live one is never stolen. (Task 4)
4. Very long or odd text (a 20,000-character command, a session name with newlines, control characters, right-to-left text): the card shows capped text and the banner never grows past its frame. (Task 9)
5. Allow pressed after the request already ended (double-click, or answered in the terminal a moment earlier): exactly one decision is ever sent and the late click is a quiet no-op. (Task 7)

---

## File Structure

New, in `Sources/IslandCore/Agents/` (pure Swift, no UI, all unit-tested):
- `AgentModels.swift`: `AgentLimits`, `AgentSessionInfo`, `AgentEventKind`, `AgentEvent`, `AgentDecision`, `AgentCardKind`, `AgentCard`, `AgentConnectionID`.
- `AgentWire.swift`: the helper↔Island message format.
- `ClaudeCodeAdapter.swift`: Claude's hook JSON in, normalized events and Claude's decision JSON out.
- `SessionLabel.swift`, `AgentInbox.swift`, `ProcessAncestry.swift`, `AgentSocketServer.swift`, `AgentHookRunner.swift`, `ClaudeSettingsEditor.swift`.

New executable: `Sources/IslandHook/main.swift` (product `island-hook`; only calls `AgentHookRunner`).

New, in `Sources/IslandUI/Agents/`: `AgentsController.swift`, `AgentAppSwitcher.swift`, `AgentsTab.swift`, `AgentBanner.swift`.

Modified: `Package.swift`, `Sources/IslandUI/App/IslandModel.swift` (tab + banner state), `Sources/IslandUI/Shell/RootView.swift`, `IslandPanelController.swift`, `Sources/IslandCore/Notch/NotchGeometry.swift`, `Sources/IslandUI/Calendar/AlertScheduler.swift`, `Sources/IslandUI/App/IslandServices.swift`, `Sources/IslandUI/Theme/IslandTheme.swift`, `scripts/build-app.sh`, `README.md`, `CHANGELOG.md`, `docs/manual-checklist.md`, and the existing tests that enumerate tabs.

---

### Task 0: Spike with real Claude Code (HARD GATE, throwaway)

Nothing after this task starts until it has run and the person has seen the result if it contradicts a premise.

**Files:**
- Create (throwaway, in the scratchpad folder, not the repo): `spike/spike-hook.sh`, `spike/settings.json`
- Create: `docs/superpowers/specs/2026-11-19-agents-spike-results.md`

**Interfaces:**
- Produces: the answers to spec items 1–5, the exact hook-settings JSON shape Claude accepts, and real payloads (as the fixtures Tasks 1 and 3 use).

- [ ] **Step 1: Write `spike-hook.sh`.** It appends a timestamp, `$1` (the event name) and all of stdin to `spike/log.txt`, and for `PermissionRequest` sleeps 120 s before exiting without output (so the terminal dialog can be observed while it waits). It records its own PID in `spike/pids.txt`.
- [ ] **Step 2: Write `spike/settings.json`** registering that script for `PermissionRequest`, `PreToolUse` (matcher `AskUserQuestion`), `PostToolUse` (async if supported), `Notification`, `Stop`, `UserPromptSubmit`, `SessionEnd`, with `"timeout": 600` on `PermissionRequest`.
- [ ] **Step 3: Run Claude Code against it only:** `claude --settings <spike/settings.json>` in a scratch directory, in a `tmux` session if `tmux` exists (otherwise ask the person to do the keypresses and say so). Ask it to run `touch <scratch>/x` (needs a permission).
- [ ] **Step 4: Item 1.** While the hook sleeps, check the terminal dialog is showing; answer it in the terminal; then check whether the hook process (from `pids.txt`) is still alive and what `log.txt` shows. Record both.
- [ ] **Step 5: Items 2–4 and the bonus.** Ask Claude a multiple-choice question (`AskUserQuestion`): record exactly what the `Notification` and `PreToolUse` payloads contain (text? options?) and whether a `PermissionRequest` also fires for it. Record whether `PostToolUse` can run asynchronously and its per-call cost. Return `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"x"}}}` once and record whether the message reaches Claude. Bonus: try `updatedInput` with answers on `AskUserQuestion`.
- [ ] **Step 6: Write the results file** (one section per item: what happened, evidence line from `log.txt`) plus the real payloads of every event, and the exact settings JSON shape.
- [ ] **Step 7: Gate.** If item 1 shows the dialog is NOT visible while the hook waits, or the hook is NOT ended when answered in the terminal AND the clearing events in Step 5 do not cover it: STOP and ask the person (do not redesign). If only item 3 is bad: drop `PostToolUse` from Task 6's hook list. Otherwise continue.
- [ ] **Step 8: Checkpoint:** `git status` shows only the results file.

---

### Task 1: Models, wire format and the Claude Code adapter

**Files:**
- Create: `Sources/IslandCore/Agents/AgentModels.swift`, `AgentWire.swift`, `ClaudeCodeAdapter.swift`
- Test: `Tests/IslandCoreTests/ClaudeCodeAdapterTests.swift`, `AgentWireTests.swift`

**Interfaces:**
- Produces (used by every later task):
  - `public typealias AgentConnectionID = UInt64`
  - `public enum AgentLimits` with `static let bannerSeconds: TimeInterval = 30`, `finishedBannerSeconds = 10`, `requestLifetime = 600`, `minimumTurnSeconds = 20`, `hookTimeoutSeconds = 600`, `maxMessageBytes = 1_048_576`
  - `public struct AgentSessionInfo: Equatable, Sendable { sessionID: String; cwd: String; transcriptPath: String?; agentID: String?; appBundleID: String? }`
  - `public enum AgentEventKind: Equatable, Sendable { case permissionRequest(tool: String, detail: String, toolUseID: String?, inputKey: String); case question(text: String, options: [String], answerable: Bool); case toolFinished(toolUseID: String?, tool: String?, inputKey: String?); case promptSubmitted; case stopped(backgroundTasksRunning: Bool); case sessionEnded }` (`inputKey` is the canonical, sorted-keys JSON of `tool_input`: it matches a `PostToolUse` to its card because `PermissionRequest` has no `tool_use_id`)
  - `public struct AgentEvent: Equatable, Sendable { session: AgentSessionInfo; kind: AgentEventKind }`
  - `public enum AgentDecision: Equatable, Sendable { case allow; case deny(message: String?); case answer(label: String); case noDecision }`
  - `public enum AgentCardKind: Equatable, Sendable { case permission, question, finished }`
  - `public struct AgentCard: Equatable, Identifiable, Sendable { id: String; kind: AgentCardKind; session: AgentSessionInfo; label: String; title: String; detail: String; options: [String]; answerable: Bool; toolUseID: String?; inputKey: String?; connection: AgentConnectionID?; createdAt: Date }`
  - `public struct AgentWireMessage: Codable, Equatable, Sendable { hookEvent: String; payload: Data; terminalBundleID: String?; blocking: Bool; timeoutSeconds: Int; attended: Bool }`
  - `public struct AgentWireReply: Codable, Equatable, Sendable { decision: String /* "allow" | "deny" | "answer" | "none" */; message: String?; answer: String? }`
  - `public enum AgentWire { static func encode<T: Encodable>(_ value: T) -> Data /* one JSON line ending in \n */; static func decode<T: Decodable>(_ type: T.Type, from line: Data) -> T? }`
  - `public enum ClaudeCodeAdapter { static func event(hookEvent: String, payload: Data, terminalBundleID: String?, attended: Bool) -> AgentEvent?; static func output(for decision: AgentDecision, hookEvent: String, payload: Data) -> Data? }` (`attended == false` gives `nil`; `output` needs the original `payload` to build the `updatedInput` of an answer)

- [ ] **Step 1: Write failing tests** in `ClaudeCodeAdapterTests.swift`, using the REAL payloads from Task 0 as string literals:
  - `aPermissionRequestBecomesACardEventWithTheFullCommand` (`tool: "Bash"`, `detail` equals the whole command).
  - `anAskUserQuestionBecomesAQuestionNeverAPermissionRequest`: arriving as `PermissionRequest` it maps to `.question`, `answerable == true` for one pick-one question and `false` for several parts or multi-select; `output(for: .allow, …)` and `.deny` for a question are `nil`; `output(for: .answer(label:), …, payload:)` equals the spike-confirmed `allow` + `updatedInput` JSON (the original `tool_input` plus the answer); a label that is not one of the options gives `nil`.
  - `stopPromptSubmitSessionEndPostToolUseAndPostToolUseFailureMapToTheirKinds` (both `PostToolUse` and `PostToolUseFailure` map to `.toolFinished` and carry `toolUseID`, `tool` and `inputKey`).
  - `everyNotificationGivesNil` (it carries no question text), `anUnattendedRunGivesNilForEveryEvent`, `aStopWithBackgroundTasksIsMarkedAsSuch`, `permissionRequestHasNoToolUseIDSoTheInputKeyIsTheSortedJsonOfToolInput`.
  - `anUnknownEventMissingFieldsGarbageAndA5MBPayloadGiveNilAndNeverCrash` (Review Focus 2).
  - `allowDenyAndAnswerEncodeToClaudesExactJson` (shapes from Task 0; `.noDecision` gives `nil`).
- [ ] **Step 2: Write failing tests** in `AgentWireTests.swift`: round trip of both message types; `decode` returns `nil` for garbage, for a line over `maxMessageBytes`, and for a valid line of the wrong type; `encode` output ends with exactly one `\n` and contains none inside.
- [ ] **Step 3: Run** `swift test --filter "ClaudeCodeAdapterTests|AgentWireTests"`. Expected: FAIL (types missing).
- [ ] **Step 4: Implement** the three files with the signatures above. The adapter reads only what it needs with `JSONSerialization` (tolerant of extra and missing fields); `detail` for a permission request is `tool_input.command` for Bash, else a one-line summary (`"<tool> <file_path>"`) plus the pretty-printed `tool_input`.
- [ ] **Step 5: Run** the same filter. Expected: PASS.
- [ ] **Step 6: Checkpoint:** `git status` shows only this task's files.

---

### Task 2: Session label

**Files:**
- Create: `Sources/IslandCore/Agents/SessionLabel.swift`
- Test: `Tests/IslandCoreTests/SessionLabelTests.swift`

**Interfaces:**
- Produces: `public enum SessionLabel { static func read(transcriptPath: String?, cwd: String, tailBytes: Int = 512 * 1024) -> String }`

- [ ] **Step 1: Write failing tests** (temp files):
  - `theLatestCustomTitleWinsOverAiTitle`
  - `anAiTitleIsUsedWhenThereIsNoCustomTitle`
  - `theFolderNameIsUsedWhenThereIsNoTitleNoFileOrAnUnreadableFile`
  - `onlyTheTailOfAHugeFileIsRead` (a 50 MB file whose title is in the last 100 KB resolves in well under a second; a title only in the first 40 MB is NOT found, so the folder name is returned)
  - `aTruncatedFirstLineInTheTailAndGarbageLinesAreSkipped`
  - `theLabelIsSingleLineAndCappedAt80Characters` (newlines, control characters and 500-character titles; right-to-left text is kept as is)
- [ ] **Step 2: Run** `swift test --filter SessionLabelTests`. Expected: FAIL.
- [ ] **Step 3: Implement** `read`: open with `FileHandle`, seek to `max(0, size - tailBytes)`, split on newlines, drop the first (possibly cut) line when the seek was not at 0, scan from the end for `"type":"custom-title"` (`customTitle`) then `"type":"ai-title"` (`aiTitle`); any error returns the folder name (`URL(fileURLWithPath: cwd).lastPathComponent`).
- [ ] **Step 4: Run** the filter. Expected: PASS.
- [ ] **Step 5: Checkpoint.**

---

### Task 3: The inbox (what is waiting, what clears it)

**Files:**
- Create: `Sources/IslandCore/Agents/AgentInbox.swift`
- Test: `Tests/IslandCoreTests/AgentInboxTests.swift`

**Interfaces:**
- Consumes: Task 1 types.
- Produces:
  - `public struct AgentInboxResult: Equatable, Sendable { var added: AgentCard?; var cleared: [AgentCard]; var announceFinished: AgentCard? }`
  - `public struct AgentInbox: Sendable { public init(); public private(set) var pending: [AgentCard] /* oldest first */; public private(set) var recent: [AgentCard] /* newest first, at most 20 */; public mutating func apply(_ event: AgentEvent, label: String, connection: AgentConnectionID?, frontmostBundleID: String?, at now: Date) -> AgentInboxResult; public mutating func connectionClosed(_ id: AgentConnectionID) -> [AgentCard]; public mutating func remove(cardID: String) -> AgentCard?; public mutating func expire(at now: Date) -> [AgentCard] }`

- [ ] **Step 1: Write failing tests**:
  - `aPermissionRequestWaitsUntilItsConnectionCloses`
  - `twoRequestsFromOneSessionAreTwoCardsAndClearingOneLeavesTheOther` (Review Focus 1: same `sessionID`, different connections and `toolUseID`s)
  - `aPostToolUseOrPostToolUseFailureClearsTheOldestCardMatchingByToolUseIDWhenBothHaveOneElseByToolNameAndInputKey`, `aPostToolUseForAnotherToolOrInputClearsNothing`, `twoIdenticalRequestsAreClearedOneAtATimeOldestFirst`
  - `stopAndPromptSubmitClearTheMainAgentsCardsOfThatSessionOnly` (cards with `agentID != nil` survive them), `sessionEndClearsEveryCardOfThatSession`, `noSessionOtherThanTheEventsOwnIsEverCleared`
  - `aPermissionCardAndAQuestionCardBothExpireAfter600Seconds` (a question is a blocking request now, so no 1800-second rule)
  - `aTurnOf19SecondsIsNeverAnnounced`, `aTurnOf20SecondsIsRecordedAndAnnouncedWhenItsAppIsNotFrontmost`, `aTurnOf60SecondsWithItsAppFrontmostIsRecordedButNotAnnounced` (turn start = the session's last `promptSubmitted`; no prompt seen means no announcement)
  - `recentKeepsTheNewest20`, `aStopWithBackgroundTasksRunningIsNeitherRecordedNorAnnounced`
  - `aSubagentEventUsesTheParentSessionsCards` (`agentID` set, same `sessionID`)
- [ ] **Step 2: Run** `swift test --filter AgentInboxTests`. Expected: FAIL.
- [ ] **Step 3: Implement** `AgentInbox` as a plain value type; card id = `"\(connection ?? 0)-\(UUID())"` style, unique per card; clearing rules exactly as in the spec ("Clearing is narrow").
- [ ] **Step 4: Run** the filter. Expected: PASS.
- [ ] **Step 5: Checkpoint.**

---

### Task 4: The private socket server

**Files:**
- Create: `Sources/IslandCore/Agents/AgentSocketServer.swift`
- Test: `Tests/IslandCoreTests/AgentSocketServerTests.swift`

**Interfaces:**
- Consumes: Task 1 (`AgentWire`, messages, `AgentConnectionID`).
- Produces: `public final class AgentSocketServer: @unchecked Sendable` with `init(socketURL: URL, ownUID: uid_t = getuid(), peerUID: @escaping (Int32) -> uid_t? = AgentSocketServer.systemPeerUID)`, `func start() throws`, `func stop()` (closes every connection), `var onMessage: (@Sendable (AgentConnectionID, AgentWireMessage) -> Void)?`, `var onClose: (@Sendable (AgentConnectionID) -> Void)?`, `@discardableResult func reply(_ reply: AgentWireReply, to id: AgentConnectionID) -> Bool` (false when that connection is gone), `static func systemPeerUID(_ fd: Int32) -> uid_t?` (uses `getpeereid`). Callbacks run on the server's own serial queue.

- [ ] **Step 1: Write failing tests** (real sockets in a temp folder; a short path such as `/tmp/isl-<uuid>/s`, since socket paths are limited to about 100 characters):
  - `theFolderIs0700AndTheSocketIs0600`
  - `aMessageArrivesWithAConnectionIdAndAReplyGoesOnlyToThatConnection` (two clients; the other client receives nothing)
  - `aReplyToAClosedConnectionReturnsFalseAndOnCloseFiredOnce`
  - `aConnectionFromAnotherUserIdIsRefusedBeforeAnythingIsRead` (inject `peerUID` returning `ownUID + 1`; `onMessage` never fires)
  - `garbageAndAnOversizedLineAreDroppedAndTheConnectionIsClosed` (Review Focus 2; a 5 MB line; the server stays healthy for the next client)
  - `aStaleSocketFileIsReplacedAndALiveOneIsNeverStolen` (Review Focus 3: leftover file with no listener → `start()` succeeds; a second server on a live path → `start()` throws and the first keeps working)
  - `stopClosesEveryConnectionAndRemovesTheSocketFile`
- [ ] **Step 2: Run** `swift test --filter AgentSocketServerTests`. Expected: FAIL.
- [ ] **Step 3: Implement** with POSIX `socket(AF_UNIX)`, `bind`, `listen`, a `DispatchSource` read source per connection, newline framing capped at `AgentLimits.maxMessageBytes`; create the folder with `mkdir` mode 0700 and `chmod` the socket 0600; "is anything listening" is a test `connect()` before unlinking.
- [ ] **Step 4: Run** the filter. Expected: PASS.
- [ ] **Step 5: Checkpoint.**

---

### Task 5: Terminal finder, hook runner and the `island-hook` executable

**Files:**
- Create: `Sources/IslandCore/Agents/ProcessAncestry.swift`, `AgentHookRunner.swift`, `Sources/IslandHook/main.swift`
- Modify: `Package.swift` (add `.executableTarget(name: "IslandHook", dependencies: ["IslandCore"])` and `.executable(name: "island-hook", targets: ["IslandHook"])`)
- Test: `Tests/IslandCoreTests/ProcessAncestryTests.swift`, `AgentHookRunnerTests.swift`

**Interfaces:**
- Consumes: Tasks 1, 4.
- Produces:
  - `public struct ProcessTable { var parent: (Int32) -> Int32?; var executablePath: (Int32) -> String?; public static let system: ProcessTable }`
  - `public enum ProcessAncestry { static func terminalBundleID(startingAt pid: Int32, table: ProcessTable = .system, bundleID: (String) -> String? = ProcessAncestry.bundleIDOfApp) -> String? }` (walks parents until an executable inside a `.app`, skipping nothing else; `nil` for tmux/ssh/no app)
  - `public enum AgentHookRunner { static func run(arguments: [String], stdin: Data, parentPID: Int32 = getppid(), margin: TimeInterval = 5, environment: [String: String] = ProcessInfo.processInfo.environment, connect: (String) -> AgentClientConnection? = AgentHookRunner.connectToSocket) -> (stdout: Data?, exitCode: Int32) }` (waits for a reply at most `timeout - margin` seconds) and `protocol AgentClientConnection { func send(_ line: Data) -> Bool; func readLine(timeout: TimeInterval) -> Data? }`. Arguments: `--socket <path> --event <name> [--blocking] [--timeout <seconds>] --managed-by-island`.

- [ ] **Step 1: Write failing tests**:
  - Ancestry: `findsTheFirstAppInTheParentChain`, `returnsNilWhenNoParentIsInsideAnApp`, `stopsOnACycleOrAMissingParent` (fake table).
  - Runner (against a real `AgentSocketServer` replying through a closure): `aBlockingEventPrintsClaudesDecisionJsonForAnAllow`, `aDenyPrintsTheDenyJsonWithItsMessage`, `anAnswerPrintsTheAllowJsonWithUpdatedInputBuiltFromTheOriginalPayload`, `unattendedIsTrueExactlyWhenTheEnvironmentSaysSdkCliOrNotAttended`, `aNoneReplyPrintsNothingAndExitsZero`, `aReportingEventSendsAndExitsAtOnceWithoutWaiting`, `noSocketFailsOpen` (exit 0, no output), `aServerThatNeverAnswersEndsBeforeTheTimeoutMinusTheMarginWithNoOutput` (`--timeout 2` with `margin: 1`: returns after about 1 s with no output), `aGarbledReplyPrintsNothing`, `aMissingOrMalformedArgumentExitsZeroWithNoOutput`.
- [ ] **Step 2: Run** `swift test --filter "ProcessAncestryTests|AgentHookRunnerTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** `ProcessTable.system` uses `sysctl(KERN_PROC_PID)` and `proc_pidpath`; the runner wraps stdin into an `AgentWireMessage` (with the terminal bundle id from `ProcessAncestry`), sends it, and for blocking events reads one reply line with `timeout - 5` seconds, then maps it with `ClaudeCodeAdapter.output(for:hookEvent:)`. `main.swift` is three lines: read stdin, call `run`, write stdout, `exit`.
- [ ] **Step 4: Run** the filter. Expected: PASS. Then `swift build --product island-hook` and run `echo '{}' | .build/debug/island-hook --socket /nonexistent --event Stop --managed-by-island; echo $?`. Expected: no output, `0`.
- [ ] **Step 5: Checkpoint.**

---

### Task 6: Connect and Disconnect (Claude Code settings)

**Files:**
- Create: `Sources/IslandCore/Agents/ClaudeSettingsEditor.swift`
- Test: `Tests/IslandCoreTests/ClaudeSettingsEditorTests.swift`

**Interfaces:**
- Produces:
  - `public enum ClaudeSettingsEditor { static func connect(into existing: Data?, helperPath: String, socketPath: String) throws -> Data; static func disconnect(from existing: Data) throws -> Data; static func isConnected(_ existing: Data?, helperPath: String) -> Bool; static func preview(helperPath: String, socketPath: String) -> String }` (throws `ClaudeSettingsError.notJSONObject` for a file that does not parse)
  - `public enum ClaudeSettingsLocation { static func settingsURL(environment: [String: String], supportDirectory: URL?, isTestCopy: Bool) -> URL }`; `static func backup(_ url: URL) throws -> URL`

- [ ] **Step 1: Write failing tests**:
  - `connectAddsMarkedEntriesForTheSixEventsAndKeepsEverythingElse` (the person's own hooks and unrelated keys survive as JSON values; the permission hook has `timeout: 600`; the five reporting hooks have `async: true`)
  - `connectTwiceAddsNothingNew`
  - `disconnectRemovesOnlyMarkedEntriesAndLeavesAnEmptyHooksKeyOutIfItEmptied`
  - `aFileThatDoesNotParseIsNeverRewrittenAndThrows`
  - `noFileMeansANewMinimalFile`
  - `theCommandsCarryTheSocketPathAndTheMarker`
  - `settingsURLHonoursClaudeConfigDirAndATestCopyNeverReturnsTheRealOne`
  - `backupWritesACopyBesideTheOriginalWithoutOverwritingAnEarlierBackup`
- [ ] **Step 2: Run** `swift test --filter ClaudeSettingsEditorTests`. Expected: FAIL.
- [ ] **Step 3: Implement** with `JSONSerialization`, events: `PermissionRequest` (blocking: `--blocking --timeout 600`, hook `timeout: 600`) and `PostToolUse`, `PostToolUseFailure`, `Stop`, `UserPromptSubmit`, `SessionEnd`, each with `"async": true` (spike item 3 and the fix round: a failing command after a terminal Yes fires `PostToolUseFailure`, not `PostToolUse`); NO `Notification` hook and NO `PreToolUse` hook (the question text arrives in `PermissionRequest`).
- [ ] **Step 4: Run** the filter. Expected: PASS.
- [ ] **Step 5: Checkpoint.**

---

### Task 7: The controller

**Files:**
- Create: `Sources/IslandUI/Agents/AgentsController.swift`, `AgentAppSwitcher.swift`
- Modify: `Sources/IslandUI/App/IslandServices.swift` (build it, `agents.start()` after `appLock.start()`, `agents.shutdown()` beside `appLock.shutdown()`), `Sources/IslandUI/App/IslandModel.swift` (the banner state below, no tab yet)
- Test: `Tests/IslandUITests/AgentsControllerTests.swift`

**Interfaces:**
- Consumes: Tasks 1–6.
- Produces on `IslandModel` (used by Tasks 8 and 9): `public private(set) var agentBanner: AgentCard?`, `public private(set) var agentMoreCount: Int`, `public private(set) var agentPendingCount: Int`, `func showAgentBanner(_ card: AgentCard, more: Int)`, `func dismissAgentBanner()`, `func setAgentPendingCount(_ n: Int)`.
- Produces:
  - `@MainActor protocol AgentServing: AnyObject { func start() throws; func stop(); func reply(_ r: AgentWireReply, to id: AgentConnectionID) -> Bool; var onMessage: ...; var onClose: ... }` (`AgentSocketServer` conforms)
  - `@MainActor protocol AgentAppSwitching: AnyObject { var frontmostBundleID: String? { get }; func bringToFront(bundleID: String) -> Bool }` + `SystemAgentAppSwitcher`
  - `@Observable @MainActor final class AgentsController { init(model: IslandModel, server: AgentServing, settingsFile: URL, helperPath: String, socketPath: String, apps: AgentAppSwitching, label: @escaping (AgentSessionInfo) -> String = { SessionLabel.read(transcriptPath: $0.transcriptPath, cwd: $0.cwd) }, now: @escaping () -> Date = Date.init, schedule: ... , isMissionControlActive: @escaping () -> Bool = { MissionControl.isActive() }); private(set) var pending: [AgentCard]; private(set) var recent: [AgentCard]; var connection: AgentConnectionState /* .notConnected, .connected, .needsRepair(reason) */; func start(); func shutdown(); func allow(_ cardID: String); func deny(_ cardID: String); func answer(_ cardID: String, option: String); func openSession(_ cardID: String); func dismissBanner(); func holdBanner(_ hold: Bool); func connect() throws; func disconnect() throws }`

- [ ] **Step 1: Write failing tests** (fakes for server, apps, clock, scheduler, model):
  - `aPermissionRequestShowsABannerAndALaterClickOnAllowRepliesAllowOnlyToItsConnection`
  - `denyRepliesDenyWithAMessageAndTheCardGoes`
  - `twoRequestsFromOneSessionAreAnsweredIndependently` (Review Focus 1, through the controller)
  - `aSecondAllowOrAClickAfterTheConnectionClosedSendsNothingMoreAndDoesNotCrash` (Review Focus 5: one reply total; the late click is a no-op)
  - `answeringInTheTerminalClosesTheConnectionAndTheCardLeavesBannerAndTab`
  - `theBannerLeavesAfter30SecondsButTheRequestStaysPendingAndKeepsItsTabBadge`; `holdingThePointerPausesTheCountdown`
  - `aFinishedBannerShowsFor10SecondsOnlyWhenTheAppIsNotFrontmost`
  - `aQuestionCardNeverGetsAllowOrDenyAndAnAnswerableOneRepliesTheChosenOptionOnlyToItsConnection`, `aMultiPartOrMultiSelectQuestionCanOnlyBeOpenedInTheTerminalAndNothingIsEverReplied`, `anOptionThatIsNotOneOfTheCardsOptionsIsRefused`, `unattendedSessionsShowNothing`
  - `openSessionBringsTheSessionsAppForwardAndWithNoAppDoesNothing`
  - `shutdownStopsTheServerSoEveryWaitingHookFallsBack` and `noBannerShowsWhileMissionControlIsUpItShowsWhenItEnds`
  - `connectWritesHookEntriesOnlyWhenCalledAndDisconnectRemovesThem` (temp settings file; a test copy never touches the real path)
  - `aServerThatCannotStartLeavesAgentsOffWithAReasonAndTheAppRunning`
- [ ] **Step 2: Run** `swift test --filter AgentsControllerTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** Messages arrive on the server queue and hop to the main actor; the controller owns an `AgentInbox`; `allow`/`deny` look up the card's `connection`, call `server.reply`, then `inbox.remove(cardID:)` (so a repeat finds nothing); only a `.permission` card ever has a reply path; after any inbox change update the model (banner = oldest pending or a finished card, `more` = the rest, pending count); an `expire` timer runs once a minute. `settingsFile` and `socketPath` come from `ClaudeSettingsLocation` and the data folder (`supportDirectory/agents/s`).
- [ ] **Step 4: Run** the filter. Expected: PASS.
- [ ] **Step 5: Checkpoint.**

---

### Task 8: The Agents tab

**Files:**
- Create: `Sources/IslandUI/Agents/AgentsTab.swift`
- Modify: `Sources/IslandUI/App/IslandModel.swift` (`case agents` in `IslandTab` with title "Agents", a symbol, `IslandTheme.agents`), `Sources/IslandUI/Theme/IslandTheme.swift` (a colour), `Sources/IslandUI/Shell/RootView.swift` (`tabView(for:)` case), the tab bar (badge from `agentPendingCount`), `Sources/IslandUI/Settings/SettingsWindow.swift` (the on/off switch appears automatically if it lists `allTabsInOrder`; check), existing tests that enumerate or count tabs.
- Test: `Tests/IslandUITests/AgentsTabTests.swift`

**Interfaces:**
- Consumes: Task 7 (`AgentsController`, and the banner state on `IslandModel`).
- Produces: `IslandTab.agents`, `struct AgentsTab: View { let controller: AgentsController }`.

- [ ] **Step 1: Write failing tests**: `theAgentsTabIsInTheTabListSettingsAndTheOrder` (a saved order from before has it appended; switching it off hides it); `theTabShowsPendingCardsWithSessionNameFolderAndAge`, `recentFinishesAndAnEmptyStateWithAConnectButton`, `aConnectionProblemShowsItsReasonAndARepairButton` (render with fakes); `theTabFitsTheUsualTabArea` (measured like `theSettingsPopupFitsTheUsualToolsTabInEveryState` in `AppLockControllerTests.swift`: busiest state with 10 pending cards scrolls instead of growing); `theTabBarBadgeShowsThePendingCount`.
- [ ] **Step 2: Run** `swift test --filter AgentsTabTests`. Expected: FAIL.
- [ ] **Step 3: Implement** the tab view in the style of `AppLockSettings.swift` (pill buttons from `PillButton`, no new controls); Connect shows `ClaudeSettingsEditor.preview` and asks for one click before writing.
- [ ] **Step 4: Run** `swift test` (whole suite, because tab-enumerating tests change). Expected: PASS.
- [ ] **Step 5: Checkpoint.**

---

### Task 9: The banner, the panel and calendar precedence

**Files:**
- Create: `Sources/IslandUI/Agents/AgentBanner.swift`
- Modify: `Sources/IslandCore/Notch/NotchGeometry.swift` (`static func agentBannerSize(for kind: AgentCardKind) -> CGSize`; permission 440×170, question 440×140, finished 380×104), `IslandPanelController.swift` (frame in `modelDidChange`, observe `model.agentBanner`, pointer hold calls `services.agents.holdBanner`, and extract `static func shouldInterceptMouse(mode:isFocusView:hasAgentBanner:) -> Bool` used for `content.interceptsMouse`), `RootView.swift` (closed-island banner and the open-island overlay show `AgentBanner` before the calendar one), `Sources/IslandUI/Calendar/AlertScheduler.swift` (new injected `isAgentBannerShowing: () -> Bool = { false }`, treated like Mission Control in `fire`).
- Test: `Tests/IslandUITests/AgentBannerTests.swift`, additions to `AlertSchedulerTests.swift`

**Interfaces:**
- Consumes: Task 7 (`AgentsController.allow/deny/openSession/dismissBanner`), Task 8 model state.
- Produces: `struct AgentBanner: View { let card: AgentCard; let more: Int; var onAllow: () -> Void; var onDeny: () -> Void; var onAnswer: (String) -> Void; var onOpen: () -> Void; var onDismiss: () -> Void }`

- [ ] **Step 1: Write failing tests**:
  - `aPermissionBannerShowsSessionNameFolderToolAndCommandWithAllowAndDenyAndMoreCount`
  - `aQuestionBannerShowsTheQuestionAndOneButtonPerOptionWhenAnswerableAndOnlyOpenInTerminalOtherwiseNeverAllowOrDeny`; `aFinishedBannerShowsAGreenTickAndTheSessionName`
  - `aBannerForASessionWithNoTerminalFoundHasNoOpenInTerminalButton` (`session.appBundleID == nil`: tmux, ssh)
  - `thereIsNoDefaultButtonAndNoKeyboardShortcutOnAllow` (the view declares no `.keyboardShortcut` and no default action)
  - `aTwentyThousandCharacterCommandAndOddTextStayInsideTheBannerFrame` (Review Focus 4: render at `agentBannerSize(for: .permission)` and check `fittingSize`; newlines/control characters/right-to-left in the label; the command area scrolls)
  - `theClosedIslandLetsClicksReachTheBannerButtonsOnlyWhileAnAgentBannerShows` (`shouldInterceptMouse`)
  - `aCalendarAlertWaitsWhileAnAgentBannerIsUpAndShowsWhenItIsGone` (scheduler retry path)
  - `aSecondAgentBannerDoesNotReplaceTheFirst`
- [ ] **Step 2: Run** `swift test --filter "AgentBannerTests|AlertSchedulerTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** Style from `AlertBanner.swift` (same background, radius, shadow); the command text is monospaced, at most 4 lines tall, scrollable, truncated to 4,000 characters with a "…" and a note. Allow is a plain button.
- [ ] **Step 4: Run** the filter, then `swift test`. Expected: PASS.
- [ ] **Step 5: Look at it.** Render the three banner kinds and the tab offscreen to PNGs (as `TmpAppLockRender` did for App lock, deleted afterwards) and view them.
- [ ] **Step 6: Checkpoint.**

---

### Task 10: Packaging, docs and the manual checklist

**Files:**
- Modify: `scripts/build-app.sh` (copy `$BIN_DIR/island-hook` to `$APP/Contents/MacOS/island-hook`, `stamp_sdk` is not needed, and `codesign "${SIGN[@]}"` it before the app), `README.md` (a row under the tabs table and a line in "Permissions and privacy": Island edits Claude Code's settings only when Connect is pressed), `CHANGELOG.md` (`## Unreleased` entry), `docs/manual-checklist.md` (an "Agents" section), `ReleaseScriptTests` only if they assert bundle contents.
- Create: `Sources/IslandUI/Agents/AgentHelperLocator.swift` with `static func helperPath(bundle: Bundle = .main, executableDirectory: URL) -> String?` (the bundle's `Contents/MacOS/island-hook`, else the helper beside the running binary for `swift run`), test in `AgentsControllerTests.swift`.

- [ ] **Step 1: Write failing test** `theHelperIsFoundInTheBundleAndBesideTheBinaryAndNilWhenMissing`.
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement** the locator and wire `IslandServices` to use it (Connect shows "Island's helper is missing" and stays off when `nil`).
- [ ] **Step 4: Edit `build-app.sh`** as above and the docs. The checklist covers everything only a real Mac shows: Connect (preview, backup, marked entries, Disconnect leaves the person's own hooks), a real Allow and Deny, answering in the terminal clears Island, a question's Open in terminal (including a Mac with the session in tmux: no button), two sessions at once, the 30-second banner then the tab badge, the finished-banner rules, Island quit mid-request (the terminal prompt appears), moving or deleting Island (the hook fails open), a test copy not touching the real settings, answering a one-part question from Island's option buttons, a several-part question showing only Open in terminal, a terminal Yes leaving the Island card until the command finishes (a known limit; also said in the README and CHANGELOG text), and `claude -p` runs showing nothing.
- [ ] **Step 5: Verify without replacing the app:** `bash -n scripts/build-app.sh`; `swift build -c release --product island-hook` (warm) succeeds and the binary exists. Do NOT run the whole script; say in the final report that `scripts/build-app.sh` is the person's step.
- [ ] **Step 6: Run the whole suite:** `swift test`. Expected: PASS, all tests (the previous 716 UI and 690 core plus the new ones).
- [ ] **Step 7: Checkpoint:** `git status`; list what is uncommitted for the person.

---

### Task 11: Final checks (executor, no new code)

- [ ] **Step 1: Safety mutations** (as done for App lock; restore the originals after each): make a reply go to the wrong connection; make a late click send a second decision; make `PostToolUse` of another tool clear a card; make a question get an Allow path; skip the uid check; keep the card after the connection closes. Each must fail at least one test. Record the list in the report.
- [ ] **Step 2: Real run on a throwaway session.** Using the Task 0 method (a temporary settings file via `claude --settings`, never the person's real one), build `swift build` Island with `--support-dir <temp>`, Connect into the temp settings, run a permission request, answer from Island and from the terminal, ask a question, finish a long turn. Record what happened in `docs/superpowers/specs/2026-11-19-agents-spike-results.md` under "End-to-end".
- [ ] **Step 3: Report** with what was and was not seen on a real screen (the banner over the notch and the Allow click need the person's eyes), and leave the version at 1.5.0 (their call).
