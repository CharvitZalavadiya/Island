# Agents tab: follow and answer your AI coding agents from the notch (Claude Code first)

Status: APPROVED 2026-11-19; the section "Changes after the spike" at the end overrides the text above where they differ. Nothing was built when it was written. Written 2026-11-19, reviewed by an independent reader
the same day; their open questions are settled below.

## Intent and why

A developer starts a task in Claude Code, then works in another window or app. When the agent needs a permission, asks a
question, or finishes, they only find out by going back to the terminal. Island already announces calendar events over the
notch; the same place should tell them what the agent needs, let them act where that is safe, and take them straight to the
session when it is not.

The person also wants this to be a base: a new **Agents** tab that later features can build on (more agents, more actions).

## What the person sees

1. **A permission request.** Claude Code wants to run a command or edit a file. A banner drops from the notch: the session's
   name, its folder, what it wants (the full command or the file), and **Allow** and **Deny**. Clicking one answers THAT
   session and the banner goes.
2. **A question it asks (multiple choice).** Island cannot answer these (see Constraints). The banner shows the session name and
   the question with its options, and an **Open in terminal** button that brings the app the session runs in to the front.
3. **Finished.** A short banner: "<session name> finished" with a green tick, shown for 10 seconds (it needs nothing from the
   person). Clicking it also goes to the session. It appears only when the person is NOT already looking at that session's
   app (that app is not frontmost) and the turn took at least about 20 seconds; quick replies stay quiet.
4. **Not answered in time.** An agent banner stays up for about 30 seconds (calendar alerts keep their 10), longer while the
   pointer is on it. Then the banner leaves but the request stays: the agent is still waiting. It is listed in the **Agents**
   tab with a badge on the tab until it is resolved.
5. **Answered somewhere else** (in the terminal, or any other app): the card disappears from the banner and the tab by itself.
6. **The Agents tab** lists what is waiting (newest first, each with the session name, folder and age) and what finished
   recently. Empty state: a **Connect Claude Code** button.

Every card carries the session name, so with several sessions running the person always knows which one is asking.

## Goals

- Approve or deny a Claude Code permission request from Island, and have the answer land in exactly the session that asked.
- Show a question with its options and jump to the session to answer it.
- Announce that a session finished.
- Keep an unanswered request alive until answered, expired or answered elsewhere, and clear it everywhere when it is.
- Show the session's name on every card.
- An agent-neutral core, so Codex and Copilot CLI (whose hooks are shaped alike) plug in later without changing the UI.

## Non-goals

- Typing a free-form command or reply into a running session (no documented way to do it for an interactive session).
- Answering multiple-choice questions from Island (unless the spike below shows it works; then it is an upgrade, not the plan).
- Running agents inside Island (rejected approach 2 below), or only watching session files (rejected approach 3).
- Codex, Copilot CLI, Gemini CLI, Cursor, OpenCode in the first version. The design must not stand in their way.
- "Always allow" or any rule that approves without the person: not in the first version.

## Anti-goals (a failure even if it technically works)

- **A fake approver.** Anything other than the person's own click deciding a request, or an answer reaching the wrong session.
- **Trapping the person or stalling the agent.** If Island is not running, crashes, or the connection breaks, the agent must
  carry on with its normal terminal prompt, exactly as if Island were not there. This is the same promise as App lock.
- **Silent changes to the person's agent configuration.** Island edits Claude Code's settings only when the person presses
  Connect, and can remove exactly what it added.
- **Slowing the agent.** The hooks that only report events must never make a tool call wait.

## Constraints and facts (what the design stands on)

From the official docs (read by a research agent on 2026-11-19; source: code.claude.com hooks, tools and sessions pages):
- Claude Code hooks can be set once in `~/.claude/settings.json` and apply to every session.
- A `PermissionRequest` hook can answer a permission prompt: `{"hookSpecificOutput": {"hookEventName": "PermissionRequest",
  "decision": {"behavior": "allow" | "deny"}}}`. It blocks until it answers. If the hook fails, is missing or times out, the
  normal prompt appears (fail-open); the default timeout is 10 minutes and can be set per hook.
- The hook input always has `session_id`, `transcript_path`, `cwd`, `permission_mode`, `hook_event_name`; permission events
  add `tool_name` and `tool_input`. `Notification` has `notification_type` (`permission_prompt`, `idle_prompt`,
  `agent_needs_input`, ...). There are `Stop`, `PostToolUse`, `UserPromptSubmit`, `SessionEnd` events.
- No hook can answer the `AskUserQuestion` tool, and nothing documented lets another program type into a running interactive session.
- Claude Code also has `type: "http"` hooks that post to a URL. Not used (see Security).
- The session's NAME is not in the hook input.

Checked on this Mac (2026-11-19): each session file (`transcript_path`) contains entries of type `custom-title`
(`customTitle`, set by `/rename` or `--name`), `ai-title` (`aiTitle`, automatic) and `agent-name`, each with the `sessionId`.
The docs call the file layout internal, so reading it must tolerate change.

From Island: it is not sandboxed (can listen on a local socket); it keeps its private data in a folder (the one given with
`--support-dir` for a test copy); an alert today is ONE `EventAlert` in `IslandModel`, replaced by the next, dismissed after 10
seconds, and not shown while Mission Control is up. Tabs are string ids kept in `IslandModel`, drawn by `RootView`, switched
on and off in Settings, and listed in the README.

## Approaches considered

1. **Hook bridge (chosen).** Claude Code's hooks call a small command that talks to Island over a private socket. Works with
   sessions the person already runs in their own terminals. Gives approve/deny, question text with a jump link, finished
   banners. Cannot answer questions or type. Other agents with similar hooks plug into the same bridge later.
2. **Island runs the agents** (Agent Client Protocol or the Agent SDK). Full control, including answering questions and typing,
   but the person would have to start agents from Island, and the sessions they run today would not appear. Works against why
   they want this. Rejected.
3. **Only watch** the session files and processes. No setup and works with any agent, but it can only notify, never approve.
   Misses the main use. Rejected.

## How the person decided, and what was left to me

Decided by the person (their words, in the conversation):
- Approach 1, Claude Code first.
- Where a question cannot be answered from Island, show a link that opens the terminal or app it came from.
- Agent banners stay longer (about 30 seconds); other alerts stay as they are.
- An unanswered request keeps waiting, listed in the Agents tab (not handed back to the terminal after 30 seconds).
- If answered in the terminal or another app, it is resolved in Island too.
- Show the session name for context.
- The answer from Island must land properly in that session; no fake approver.
- A new tab, as the base for future features.
- After the design review (they took my picks): the finished banner shows only when that session's app is not frontmost and the
  turn took at least about 20 seconds, for 10 seconds; and a waiting request lives at most 10 minutes (then the terminal
  prompt is the only place left to answer and the card goes).

My calls, for the person to check:
- **Command hooks, not Claude Code's http hooks.** An http hook posts to a localhost port that any program could grab first and
  answer "allow"; a private socket in a folder only the user owns cannot be taken that way.
- **The helper command** is a small executable shipped inside `Island.app` and called by its full path from the hook config. If
  Island is moved or deleted the command is not found, which Claude treats as a non-blocking error: the normal prompt appears.
  **Connect** can be pressed again to repair the path.
- **Connect Claude Code** shows what it will add to `~/.claude/settings.json` and writes it only after a click. Each entry it
  adds is marked so **Disconnect** removes only those and leaves the person's own hooks untouched. It backs up the file first.
- **The session label** is: `custom-title`, else `ai-title`, else the folder's name. Read from the end of the session file (the
  titles are appended again and again), at most a few hundred KB, never the whole file; any failure gives the folder name.
- **Finding the app to jump to:** the helper reads its own parent processes to find the terminal or editor it runs in
  (Terminal, iTerm2, Ghostty, VS Code, ...) and sends that app's id with the event. Jumping brings that app to the front (no
  permission needed). Jumping to the exact tab is a later upgrade (it needs a per-app Automation permission).
- **The queue.** Several sessions can ask at once. The banner shows the oldest unanswered request first with a count ("+2
  more"); the tab lists all. An agent banner is not replaced by a calendar alert; the calendar alert waits until the banner
  is answered or gone (it is ten minutes ahead, so a short wait costs nothing).
- **Allow is a deliberate click.** No default button bound to Return, no keyboard shortcut in the first version.
- **Same hide rules as calendar alerts** (not over Mission Control).
- **Phase 1 events:** `PermissionRequest` (blocking), `Notification` (for questions), `Stop`, and the clearing events below.

## Security model

Threat: another program (another user, or another process, or something squatting a port) deciding a request or reading
commands; an answer landing in the wrong session. Not in scope: malware already running as the same user, which could edit
the hook config directly anyway.

1. The socket lives in a folder owned by the user with mode 0700, the socket mode 0600. Island checks the connecting
   process's user id on every connection and refuses any other.
2. **An answer travels only on the connection that carried its request.** Island makes the request id; the decision is written
   back to that one connection and nowhere else. If that connection has closed, the answer is dropped. This is what makes
   "lands in the right session" true by construction.
3. A forged request cannot approve anything real: its only effect is an answer sent back to the forger.
4. Island never decides on its own. Only the person's click does.
5. Commands are shown in full (long ones scroll), so the person approves what will actually run.
6. Island's own agent files hold no secrets; the hook config edit is the only change outside Island's folder, and is consented to.

## When something goes wrong (always fail open)

- Island not running, socket missing, helper missing: the helper exits with no decision; the terminal prompt appears.
- Island quits or crashes while a request waits: every waiting connection closes, every agent falls back to its prompt.
- The helper waits no longer than the hook's timeout minus a margin, then exits with no decision.
- A garbled message from the helper is ignored (and never answers anything).

## Clearing a request that was answered elsewhere

Two signals, both used:
1. The waiting hook's process is ended by Claude Code once the person answers in the terminal; the helper's connection to
   Island closes and the card goes. (UNVERIFIED: this must be tested with real Claude Code.)
2. The same session sends its next event (the tool ran: `PostToolUse`; the person typed: `UserPromptSubmit`; it finished:
   `Stop`; the session ended: `SessionEnd`). Any of these resolves that session's open cards. These reporting hooks run without
   making the agent wait.

A question card (no waiting hook) clears by signal 2 only, and also expires after a while with no news.

## To verify first (a short throwaway spike, in a temporary folder with its own settings file, not the person's real one)

THE SPIKE IS A HARD GATE: nothing in Phase 1 that waits on the person is built until it has run. If it contradicts a premise
(most of all item 1: the terminal's own dialog must be showing while Island's hook still waits, and must be able to end the
hook), work stops and the person is asked how to change the design; it is not re-decided silently. If item 3 shows the
reporting hooks cost too much, `PostToolUse` is dropped and clearing relies on signal 1, `Stop` and `UserPromptSubmit`.

1. Is the `PermissionRequest` hook ended when the person answers in the terminal (signal 1)?
2. What exactly does the question look like to a hook (`Notification` payload; a `PreToolUse` hook matching `AskUserQuestion`):
   text and options available?
3. Can reporting hooks be made non-blocking, and what do they cost per tool call?
4. The exact `deny` output (does it take a message the agent sees?).
5. Bonus: can a `PermissionRequest`/`PreToolUse` hook with `updatedInput` answer `AskUserQuestion`? If yes, Island can answer
   questions and the jump link becomes the fallback. If not, nothing in this plan changes.

## Settled after the design review (my calls, for the person to check)

- **Questions never get Allow/Deny.** If `AskUserQuestion` arrives as a blocking `PermissionRequest`, the helper exits with no
  decision (the terminal shows it as usual) and Island draws a question card. If the question text and options are only
  visible to a `PreToolUse` hook matching `AskUserQuestion` (spike item 2), Connect adds that one hook too. With no options
  available the card says "<session> has a question for you" and offers Open in terminal.
- **`Notification` types:** `permission_prompt` is ignored (the `PermissionRequest` card already covers it) and `idle_prompt`
  is ignored (the finished banner covers it). Only a question notification makes a question card.
- **Clearing is narrow.** A card for a blocking request is cleared only by its own connection closing, or by that session's
  `Stop`, `UserPromptSubmit` or `SessionEnd` (the turn is over, so the hook is over). A `PostToolUse` clears a card only when it
  carries the same `tool_use_id` (if the payload has one). Another tool finishing never clears a card, because parallel tool
  calls and subagents share a `session_id`. If a card is cleared while its connection is still open, the helper is told "no
  decision" and exits, so nothing is left waiting with nothing on the screen.
- **How long a request waits:** Connect writes an explicit hook timeout of 10 minutes. After that the helper steps aside, the
  terminal prompt is the only place left to answer, and the card goes. A question card with no news for 30 minutes goes too.
- **Which sessions get cards:** every session whose hooks fire, including subagents (labelled with the parent session's name)
  and sessions inside the desktop app or an editor. A session with no terminal found (tmux, ssh) still gets its cards, without
  the Open in terminal button. Non-interactive runs (`claude -p`) are shown only if the spike finds a way to tell them apart
  AND a request there can actually be answered; otherwise they are ignored.
- **Test copies cannot touch the real configuration.** Connect takes the settings file path and the socket path as inputs.
  It honours `CLAUDE_CONFIG_DIR`. An Island started with `--support-dir` writes its hook entries to a settings file inside
  that folder, never to `~/.claude/settings.json`, unless the person points it there. The socket path is passed in the hook
  command line, so a hook always talks to the Island that wrote it.

## Phasing

- **Phase 1 (this design):** Claude Code. Socket server, the bridge helper, Connect/Disconnect, the Agents tab, the banners.
  The events inside Island are agent-neutral (session, agent kind, request kind, label, folder, app to jump to).
- **Later:** Codex and Copilot CLI (blocking permission hooks of the same shape), then Gemini CLI, Cursor, OpenCode
  (notify-only first). Each gets an adapter, not a new UI.

## How it will be checked

Fakes for the socket, the clock and the Mac's apps (as App lock does); contract tests that feed captured hook payloads in and
check the exact JSON out; tests for every fail-open path and for "the answer goes to the right connection"; mutations of the
safety rules, as for App lock; a manual checklist for the parts needing real Claude Code and real windows.

## Left to the builder

Names and file layout; the wire format between helper and Island; how the helper is built and signed into the bundle
(including the universal release build); animations and exact sizes; how many finished sessions the tab remembers; the
wording of the cards.

## Changes after the spike (2026-11-19)

The spike ran against real Claude Code 2.1.287 (results: `2026-11-19-agents-spike-results.md`). The person decided the two
starred items; the rest follow from the findings.

- * **A terminal "Yes" does not end the waiting hook** (a terminal No or Esc does). A card for a request answered "Yes" in the
  terminal therefore stays until the tool finishes (`PostToolUse`) or the turn ends (`Stop`). Accepted by the person; written
  in the README, CHANGELOG and checklist.
- * **Island answers multiple-choice questions** (the bonus worked: a `PermissionRequest` hook returning `allow` with
  `updatedInput` carrying the answer). One question part, pick-one: option buttons. Several parts or multi-select (not tested):
  Open in terminal only.
- A question arrives as a blocking `PermissionRequest`, so a question card is a blocking card (lifetime 10 minutes, no
  separate 30-minute rule), and no `Notification` or `PreToolUse` hook is installed.
- `PermissionRequest` has no `tool_use_id`: a `PostToolUse` clears the oldest pending card of that session whose
  `tool_use_id` matches when both have one, else whose tool name and canonical `tool_input` are equal.
- `Stop` and `UserPromptSubmit` clear only the main agent's cards (a subagent's cards, with an `agent_id`, survive them);
  `SessionEnd` clears all. A `Stop` with background tasks still running is not a finished turn.
- Reporting hooks (`PostToolUse`, `Stop`, `UserPromptSubmit`, `SessionEnd`) are installed with `"async": true`.
- `claude -p` runs (told apart by the hook's environment, not the payload) are ignored in this version.
- A command that fails after a terminal "Yes" fires `PostToolUseFailure` (not `PostToolUse`), so that hook is installed too
  (async) and clears the card the same way; Esc on a question ends its waiting hook with no further event.

## Changes after first use

- The Open in terminal button was removed after first use (it did not work reliably). Finished-banner click and recent-row click
  still open the session.
