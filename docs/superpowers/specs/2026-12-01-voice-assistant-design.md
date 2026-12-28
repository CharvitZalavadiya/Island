# Voice assistant: double-tap Control, speak a command, Island does it or hands it to Claude Code in iTerm

Status: DRAFT 2026-12-01, waiting for the person's approval. Nothing is built. Written after a conversation with the person;
the section "Calls I made" lists what they did not say themselves.

## Intent and why

The person wants Island to be a voice assistant. They double-tap the Control key; the island drops into its quick view (like the
timer) with a listening animation on the left and their words appearing as they speak. Then they can say anything, from
"open YouTube" to a long chain such as "open iTerm, start a new Claude session, check Jira, take the tasks on my to-do board one
by one, solve them, open PRs and send them on Teams to <person>". They want it to behave like an assistant: any request should
be handled, not only a fixed list. When the work is big they want to **watch it happen in an iTerm window**, not have it run
out of sight.

The person's own words for the end goal: "I should be able to give commands and it should be able to do as well."

## What the person sees

1. **Start.** Control is pressed and released twice quickly. The island opens its quick view: an animated listening mark on the
   left wing, a live transcript under the notch. The microphone is on only from this moment.
2. **Speaking.** Words appear as recognised. Listening ends when the person goes quiet for about 1.5 seconds, or double-taps
   Control again, or after 60 seconds at most. While listening Island does not take keyboard focus, so the person's typing is
   never disturbed; clicking the island's Cancel button discards everything.
3. **Check what it heard.** The final text stays on screen with a short countdown (3 seconds), a Send button and a Cancel
   button. During this step only, Island's own panel takes keyboard focus, so Return sends now and Esc cancels, and those two
   keys go to Island alone, not to the app that was in front (handled by the panel itself; no system-wide key capture). When the
   step ends, focus goes back to the app the person was using. Nothing is run until this step ends. A misheard command must
   never start work by itself.
4. **Quick lane (instant, no model).** If the text is one of the simple commands (below), Island does it at once and the banner
   says what it did ("Opened Safari", "Opened youtube.com in Arc").
5. **Claude lane (everything else).** Island opens iTerm in a new window, starts `claude` in it with the person's words as the
   first prompt, and brings iTerm to the front. The banner says "Sent to Claude in iTerm". From here it is an ordinary Claude
   Code session: the Agents tab and banners Island already has show its permission requests, questions and "finished".
6. **Nothing happens out of sight (the person's rule).** Every step shows in the island as it happens, in plain words: "Heard
   it", "Opening iTerm", "Starting Claude", "Prompt sent", or for the quick lane "Opening youtube.com in Arc". The Claude lane
   never runs hidden: iTerm is opened first, comes to the front, and stays there so the person watches Claude start and work.
   A step is shown as done only after it really succeeded (iTerm is running with a window; the prompt has been given to
   Claude), and if a step fails the island says which one and stops, rather than carrying on.
7. **Could not do it.** Microphone or speech permission missing, iTerm not installed, nothing heard: a banner says exactly that
   and what to do. It never fails silently.

```
 listening           check                 sent
 ▂▅▇▅▂ "schedule…"   "schedule a meet…"    ✓ Sent to Claude in iTerm
                     [Send 3s]  Esc cancels
```

## Goals

- Double-tap Control from anywhere opens listening; the person can go from speech to a running task without touching the
  mouse.
- The quick lane handles the simple commands instantly: open an app by name; open a website by name (known sites) or by spoken
  address; search a known site for a phrase ("search YouTube for lo-fi").
- "Open <name>" looks for an installed app first; if none matches, it opens the website for that name in the default browser
  (this is the person's own YouTube example).
- Anything the quick lane does not recognise goes to the Claude lane, so no request is refused for being outside a list.
- The Claude lane is a visible iTerm session with a normal Claude Code session, so the person can watch, interrupt and type into
  it.
- Island's existing Agents feature shows that session's approvals and results with no extra work.
- Works fully on a Mac with no API key: speech recognition is on-device; the thinking is Claude Code, which the person already
  runs.

## Non-goals (first version)

- Spoken replies. The assistant answers on screen and in iTerm, not by voice.
- Approving or denying Claude's permission requests by voice. Those stay a click, as now.
- A wake word ("hey Island"), or listening continuously.
- Island calling any model or service itself, and Island holding any Google, Jira, Teams or GitHub credentials. Those belong to
  Claude Code and its connectors on the person's Mac.
- A model deciding which lane to use (approach B in the conversation). It can be put in front of the two lanes later.
- Windows, Linux, or macOS before 14.2 (the app's existing minimum).

## Anti-goals (a failure even if it technically works)

- **Acting on a misheard command.** Nothing runs before the person has seen the text and the countdown ended or they pressed
  Send.
- **Spoken words becoming shell code.** What the person says is untrusted text. It must never be built into a shell or
  AppleScript string by joining text; it is handed over as data (for example through a file the command reads), and a test
  proves quotes, backticks, `$(...)`, semicolons and newlines arrive unchanged.
- **A microphone that stays on.** Audio is captured only while Island is visibly listening, stops on every exit path (send,
  cancel, silence, timeout, error, app quit), and no audio is stored.
- **Stealing the Control key.** A single Control press, Control held for a shortcut (Ctrl+C, Ctrl+click) or Control combined with
  any other key must never count as a tap or be blocked. Island only listens to the key; it does not swallow it.
- **Hiding the work.** Nothing runs out of sight, quick lane or Claude lane: each step is shown as it happens, big tasks run in
  a visible iTerm window, and if iTerm cannot be opened the person is told and nothing runs in the background in its place. A
  launch that only looks right is a failure: the steps are checked, not assumed.
- **Fake confirmation.** The banner must not say "Opened" or "Sent" until the app or iTerm launch actually succeeded.

## Constraints and facts

- **Double-tap Control.** Control is a modifier key, so it is seen as a modifier-change event, not a key press. Seeing it
  system-wide needs the macOS Input Monitoring permission (the app already asks for Accessibility for the keyboard lock). A
  "tap" is Control down then up with no other key in between; two taps within a short gap (to be tuned, about 0.4 s) open
  listening.
- **Speech.** Apple's Speech framework can recognise on-device, offline. Which languages work on-device on this Mac is not yet
  checked. The person may speak a mix of languages; that has to be tried (see the spike in "Left to the builder").
- **Permissions.** Microphone, Speech Recognition, and Automation (permission to control iTerm) each show a one-time system
  prompt. The app's hardened-runtime signing needs the matching entitlements and Info.plist texts (microphone entitlement is
  already there).
- **Claude Code starts with a prompt.** `claude "<prompt>"` opens an interactive session whose first message is the prompt.
- **Where Jira and similar tools come from.** The person's global rules say Jira is reached through the `.mcp.json` of the
  project the session runs in. So the folder the new session starts in decides what it can reach. See "Decisions still open".
- **Agents tab already exists.** The hook bridge shows permission requests, questions and finished banners for any Claude Code
  session that has been connected, including one started from here.
- **CI runs on macOS 15 with no microphone or iTerm.** All hardware and system-prompt parts are behind small protocols with
  fakes, as the rest of the app does.

## Approaches considered

- **A. Two lanes, Claude as the fallback (chosen).** Simple patterns run instantly in Island; everything else starts a
  visible Claude session in iTerm. No API key, no extra cost, and nothing is refused. Trade-off: the quick lane only understands
  fixed phrasings; a phrasing it misses simply takes the slower Claude lane.
- **B. A model classifies every command.** Handles loose phrasing, but adds 2 to 4 seconds to every command, needs an API key
  and cost, and puts a second decision-maker in front of Claude Code. Rejected for now; it can sit in front of A later.
- **C. Everything goes to iTerm and Claude.** Simplest, but "open YouTube" takes 10 seconds or more and opens a session.
  Rejected.

The person chose A and added that any kind of request must be handled. Lane 2 is the catch-all that covers that.

## The design

Pure logic in `IslandCore` (testable anywhere), system pieces in `IslandUI`:

- `ControlTapDetector` (core): a small state machine fed with "control changed / another key pressed / time". Emits
  `doubleTap`. Tuned by one gap value.
- `VoiceCommandRouter` (core): text in, one of `openApp(name)`, `openSite(url)`, `searchSite(site, query)`,
  `askClaude(text)` out. Fallback is always `askClaude`.
- `ClaudeLaunchPlan` (core): builds what iTerm will run from the transcript without joining it into a command string
  (prompt written to a private temporary file that is removed after use; the command reads it).
- `SpeechListener` (UI, protocol with a fake): starts, streams partial text, reports silence, stops; owns the microphone.
- `ITermLauncher` / `AppOpener` (UI, protocols with fakes): open a new iTerm window running the launch plan; find and open an
  app by name; open a URL in the default browser.
- `VoiceController` (UI, `@Observable @MainActor`): state `idle → listening → confirming → running/done/failed`, countdown,
  cancel, owns the cleanup on every exit. Injectable clock, like `AgentsController`.
- A new live activity for the left wing (listening animation) and a banner for the transcript and results, reusing the
  existing quick-view and banner machinery.
- Settings: on/off switch (off until the person turns it on and grants permissions), the folder new sessions start in, and
  nothing for the terminal: iTerm only in this version (Terminal.app is a non-goal; if iTerm is not installed the person is
  told so and nothing else runs).

## How it is checked

- Core: unit tests for the double-tap rules (single tap, hold, tap with another key, slow second tap, three taps), the router
  (many phrasings, near misses fall to Claude), and the launch plan (hostile text survives unchanged).
- UI: the controller with fakes (every exit stops the microphone; nothing runs before confirmation; failure messages), plus the
  offscreen rendering tests the app already uses for the banner.
- Real hardware, by hand, listed in the manual checklist: microphone and speech in the person's languages, iTerm launch and
  prompt delivery, permission prompts, Control tap not interfering with other apps.

## Calls I made (not said by the person; they can overrule)

- The 3-second check-and-send step, and Esc to cancel.
- Stop listening after 1.5 s of quiet, or a second double-tap, or 60 s.
- Off by default until switched on.
- Quick-lane scope: open app, open site, search a site, nothing else.
- Unknown "open X" that is neither an installed app nor a known site goes to Claude instead of guessing a website.
- Prompt handed over through a temporary file, not in the command text.
- On-device recognition only; no cloud speech (unless the person says otherwise, see "Decisions still open").
- Keys during the check step: the panel takes focus for that step only (see "What the person sees"), so Return and Esc never
  leak into the app in front. A system-wide key capture was rejected because it breaks the "only listens" promise.
- The Claude session is started as a plain `claude "<prompt>"`: no flag that skips or loosens permission prompts, so the
  person's approvals and rules (including "ask before posting to Teams") stay in force and still appear in the notch. Whether a
  new folder's workspace-trust prompt appears first, and whether the prompt waits for it, is checked in the spike. A mode that
  accepts more automatically can be added later as the person's own opt-in.
- If Claude Code has not been connected to Island yet (the Agents tab's Connect button), the first voice session shows a short
  note offering Connect, once; the session itself still starts.
- Terminal.app is not supported in this version.

## Proposed by me, not yet confirmed by the person

- **Folder a voice-started Claude session starts in:** one default folder chosen in Settings. Until it is chosen, the first
  voice request asks the person to pick one; it does not silently use the home folder. (It matters because Jira's `.mcp.json`
  and the repo are only reachable from the right folder.) Folder by spoken name can be added later.
- **Speech languages:** on-device recognition only. The spike checks which of the person's languages it handles well; no audio
  leaves the Mac unless the person agrees to Apple's server-side recognition after seeing the result of that spike.

## Not yet checked

- Whether a spoken request such as "schedule a Meet with <person> at 5 tomorrow" really works from a fresh session depends on
  which connectors that Claude account has; not yet checked from a new session.

## Left to the builder

Exact tap gap, silence length, countdown; the listening animation's look; the list of known sites; app-name matching; how the
temporary prompt file is made private; the Settings layout; how permission prompts are guided; file names and test structure.
Spike first: recognition quality and language support on-device on this Mac; and the exact iTerm automation calls that open a
window and run the command.

## Spike results

Run 2026-12-01 on macOS 27.0.1 (build 26A434), Claude Code 2.1.323, iTerm installed at /Applications/iTerm.app. No product code
was written; scripts live in the session scratchpad only.

### (c) On-device speech languages on this Mac

`SFSpeechRecognizer.supportedLocales()` returns 62 locales; only 5 report `supportsOnDeviceRecognition == true`:
`en-ID, en-IN, en-PH, en-SA, en-US`. Nothing else, and in particular no non-English language.

- `en-US`: on-device yes. `en-IN`: on-device yes. `hi-IN`: in the supported list, but **on-device no** (the framework logged
  "No Assistant asset for language hi-IN"; every locale that is not on-device logged the same line, so the Hindi model is simply not
  installed here, it may be installable in System Settings, not checked).
- Consequence for the design: English (US or Indian accent) works fully on-device. Hindi, or Hindi mixed with English, cannot
  work under the "on-device only" rule on this Mac as it stands. Only the speech language setting decides this; it should
  default to the system locale if that is on-device, else `en-IN`/`en-US`, and Settings should list only on-device locales. If the
  person wants Hindi, that needs either the Hindi on-device asset installed (then re-check) or a decision to allow Apple's
  server-side recognition, which the design currently forbids.
- Only the support flags were read. The microphone was not started and no authorization was requested, so recognition
  quality in the person's accent is NOT checked.

### (a) iTerm automation call that works

This exact call opened a new iTerm window, ran the command in it and returned `2 5292` (window count, new window id), exit 0:

```
osascript \
 -e 'on run argv' \
 -e 'tell application "iTerm"' \
 -e 'activate' \
 -e 'set w to (create window with default profile)' \
 -e 'tell current session of w to write text (item 1 of argv)' \
 -e 'return ((count of windows) as text) & " " & ((id of w) as text)' \
 -e 'end tell' \
 -e 'end run' \
 'echo island-spike'
```

- The command text travels as `item 1 of argv`, never inside the script text, so it fits the "spoken text is never joined into a
  script" rule.
- Reading the new window back (`contents of current session of window id 5292`) showed the typed line and its output
  `island-spike` at the prompt, so "iTerm has a window and the command ran" can be checked after the fact. The return value
  gives the window id; `count of windows` was 2 because iTerm was not running before and started with one restored window.
- First-run Automation prompt: **not seen**. The call ran straight through, so Automation for iTerm was either already granted to
  the process that ran it (the terminal/agent host here) or not required. This does not show what a freshly built Island.app
  will see; its own first-run prompt (and the `NSAppleEventsUsageDescription` text) is still to be tested by hand.
- The window was closed afterwards with `tell application "iTerm" to close window id 5292`. iTerm itself was left running with
  the one restored window (id 228) that it opened at launch, which this spike did not create.
- `write text` types the string into the session's input and presses Return, so it relies on the shell being ready. Not tested:
  a slow-starting shell (the typed text should queue in the terminal, but this run did not prove it). Task 4 should send one
  short command and not rely on timing.

### (b) `claude "<prompt>"` with a leading `-`, and the trust prompt

- `claude --help` shows the usage `claude [options] [command] [prompt]`, so `claude "<prompt>"` is the documented way to start an
  interactive session with a first prompt. Not run for real (it spends the person's tokens, and the controller said not to).
- A stub `claude` that prints its arguments showed what the shell hands over: `claude "hello"` gives one argument;
  `claude -- "hello"` gives `--` then `hello`; a prompt `-rm -rf "x" \`id\` $(id); y` read from a file with
  `"$(cat file)"` arrives as one argument, byte for byte, with no expansion, both with and without `--`. So the shell side is
  safe provided the prompt is expanded inside double quotes.
- **UNVERIFIED:** whether the real `claude` treats the argument after `--` as the prompt. `claude --help` does not mention `--`.
  Without `--`, a prompt that starts with `-` would be read as an option (error or wrong flag) by any ordinary option parser.
  Decision for Task 4: use `claude -- "$(cat <file>)"` only if a real check confirms `--` works; otherwise guard in the plan
  itself, for example by never letting the prompt start with `-` (prefix it with a neutral word or space, e.g. a fixed lead-in
  line) and have the test cover it. The one real run needs the person's okay.
- **UNVERIFIED:** whether a first run in a folder Claude has not seen shows the workspace-trust prompt before using the prompt
  argument. `claude --help` only says the trust dialog is skipped in non-interactive mode (`-p`, or stdout not a TTY), which
  implies an interactive session does show it. If it does appear first, the prompt may be typed into the trust dialog or wait
  behind it; this contradicts nothing in the design but the "Prompt sent" step must not be shown as done just because the
  command started. Mitigation already in the design: the person picks one default folder in Settings, so the trust prompt is
  a first-use event for that folder only.

### Anything that contradicts the design

- "Which languages work on-device is not yet checked" is now answered: only English variants (en-US, en-IN, en-PH, en-SA, en-ID).
  The design's mention of speaking "a mix of languages" cannot be met on-device here for Hindi.
- The "iTerm window opened and prompt given" check in "What the person sees" step 6 can be implemented as: the osascript call
  returns without error and a window id, optionally followed by reading the window contents. It cannot prove Claude received
  the prompt; that part stays unconfirmed beyond "command typed".
