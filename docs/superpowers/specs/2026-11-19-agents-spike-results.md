# Agents tab: results of the Task 0 spike with real Claude Code

Written 2026-11-19. Throwaway spike; nothing in the app changed. Spec: `2026-11-19-agents-tab-design.md`, section "To verify first".

- **Claude Code version:** `2.1.287 (Claude Code)` (`/opt/homebrew/bin/claude --version`). Model for all runs: `--model haiku` (Haiku 4.5).
- **How it was run:** no `tmux` on this Mac, so the interactive TUI was driven through a Python `pty` script (with a small vt100 screen emulator, so the terminal dialog could be read as text). Every run was `claude --settings <scratch>/settings*.json --model haiku --permission-mode default --strict-mcp-config --mcp-config '{"mcpServers":{}}'` from a scratch working directory; the hook script only logs, sleeps, optionally prints a canned answer, and exits. Nothing under `~/.claude` was edited (Claude Code itself wrote its own session transcripts there, as it always does).
- **Evidence format:** log lines are `<epoch seconds.millis> <KIND> <event> pid=<hook pid> ...` from the spike's `log.txt`. `START`/`END` are the hook process starting and exiting, `SIGNAL TERM` means Claude Code sent the hook process SIGTERM. Paths of the scratch folder are shortened to `/tmp/agents-spike` in this file.
- **The person's own hooks also ran.** Their real hooks from `~/.claude/settings.json` (Notification, PermissionRequest including two PermissionRequest hooks, PostToolUse, PreToolUse, SessionEnd, SessionStart, Stop, StopFailure, SubagentStop, UserPromptSubmit) ran alongside the spike hook in every run and were not separately recorded. None of them answered a permission request in these runs (the terminal dialog always stayed up until answered by the spike's own canned output or by typing), but all timings below were measured with them present.
- **Launch environments.** Interactive runs: started by `driver.py` on a pty with every `CLAUDE*`, `ANTHROPIC*` and `AI_AGENT` variable removed from the environment and `TERM=xterm-256color`, `COLUMNS=150`, `LINES=50` set. The first two `claude -p` runs (P1 and P2) were meant to be scrubbed the same way but were NOT: they were launched as `env $UNSET claude -p ...` in zsh, where an unquoted variable is not word-split, so nothing was removed and those two runs inherited the spike harness's own `CLAUDE_*` variables. That is why `CLAUDE_EFFORT=xhigh` and `CLAUDE_CODE_EXECPATH` appeared only in them; both are inherited from the harness, not set by Claude Code for hooks. Fix round 1 re-ran both sides with one identical scrubbed environment (section "Non-interactive `claude -p`").
- **How the "terminal answer" was given:** by typing the keys into the pty (`Enter` on option 1 = Yes, `Down Down Enter` = No, `Esc` = cancel).

## Verdicts

| # | Question | Verdict |
|---|---|---|
| 1 | Is the `PermissionRequest` hook ended when the person answers in the terminal? | **Partly.** The terminal dialog IS showing while the hook waits (yes). Answering **No** or **Esc** in the terminal ends the hook (SIGTERM), also Esc on an `AskUserQuestion` dialog. Answering **Yes** does NOT end it: the hook kept running until the spike script's own 120 s sleep ended (whether Claude kills a Yes'd hook at the configured 600 s was not tested), while the tool ran and the turn finished. Clearing for the Yes case must come from the next event: `PostToolUse` when the tool succeeds, `PostToolUseFailure` when it fails (tested), then `Stop`. |
| 2 | What does a question look like to a hook? | **`PermissionRequest` (tool_name `AskUserQuestion`) and `PreToolUse` carry the full question text and all options.** The `Notification` carries neither (only "Claude needs your permission", `permission_prompt`). A `PermissionRequest` DOES fire for `AskUserQuestion`, and it blocks. |
| 3 | Can reporting hooks be non-blocking, and what do they cost? | **Yes.** `"async": true` on a `PostToolUse` command hook is accepted and honoured: a hook that ran 6.05 s did not delay the next step (next event 1.36 s later); the same hook without `async` delayed it to 7.60 s. A hook invocation costs about 33 to 47 ms measured inside the script (its own START to END timestamps, mean 38 ms over 66 calls; this excludes bash startup and Claude's spawn of the process). |
| 4 | Exact `deny` output; does the message reach the agent? | **Yes.** `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"x"}}}` produced a tool result `x` with `is_error: true`, which the model quoted back. |
| 5 | Bonus: can `updatedInput` answer `AskUserQuestion`? | **Yes.** A `PermissionRequest` hook returning `behavior: allow` with `updatedInput` = the original `tool_input` plus `answers` made Claude Code skip the dialog and tell the model the chosen answer. |
| Gate | Step 7 | **Continue.** The dialog is visible, the Yes case is covered by `PostToolUse`/`Stop`, No/Esc by the hook being ended, and item 3 is good. Several premises in the spec are contradicted in detail, see "What this changes for the plan". The person should see them before Task 1. |

## The exact hook settings shape Claude Code accepted

Confirmed empirically on Claude Code 2.1.287 by loading it with `--settings` (the docs page, as summarised by a fetch tool, was wrong on async, `tool_use_id` and `tool_output`, so it is not relied on): every event below fired, `timeout` and `async` were honoured. Shape: `hooks.<EventName>` is an array of `{ "matcher"?: string, "hooks": [ { "type": "command", "command": string, "timeout"?: seconds, "async"?: bool } ] }`. `matcher` is only used by tool events (omit it for the others). `timeout` is in **seconds**. The hook process is run with the JSON payload on stdin; its parent process is the `claude` process itself (`ppid` in the log).

```json
{
  "hooks": {
    "PermissionRequest": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "/tmp/agents-spike/spike-hook.sh PermissionRequest",
            "timeout": 600
          }
        ]
      }
    ],
    "PreToolUse": [
      {
        "matcher": "AskUserQuestion",
        "hooks": [
          {
            "type": "command",
            "command": "/tmp/agents-spike/spike-hook.sh PreToolUse"
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "/tmp/agents-spike/spike-hook.sh PostToolUse",
            "async": true
          }
        ]
      }
    ],
    "Notification": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "/tmp/agents-spike/spike-hook.sh Notification"
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "/tmp/agents-spike/spike-hook.sh Stop"
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "/tmp/agents-spike/spike-hook.sh UserPromptSubmit"
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "/tmp/agents-spike/spike-hook.sh SessionEnd"
          }
        ]
      }
    ]
  }
}
```

(Replace the `command` paths with the real helper. In the spike the command line was `<script> <EventName>`, the event name is also inside the payload as `hook_event_name`.)

Extra events registered in a second settings file (`SubagentStart`, `SubagentStop`, `PostToolUseFailure`, `PermissionDenied`, and `PreToolUse` with `"matcher": "*"`) loaded the same way. `PostToolUseFailure` was later registered as `{ "hooks": [ { "type": "command", "command": "<script> PostToolUseFailure", "async": true } ] }` (same shape, async accepted) and fired when a Bash command failed, see Block G. `PermissionDenied` never fired in the runs where it was registered (terminal No, Esc incl. Esc on an `AskUserQuestion`, subagent with hook allow).

Hook stdio: the hook's stdin/stdout/stderr are **unix sockets** (not pipes, not a tty: `lsof` shows `unix`), and the hook process is its own process-group leader (`pgid` = its own pid).

## Item 1: ended when answered in the terminal?

**Dialog visible while the hook waits: yes.** The terminal showed `Do you want to proceed? 1. Yes 2. Yes, and always allow ... 3. No` (and, for the question, the numbered option list) while the hook process was alive and sleeping. Hook START and the screen capture:

```text
1795111259.957 START PermissionRequest pid=23414 ppid=23022
```

```text
screen at 23:31:02 (the hook's START line is above and its END line only comes at the script's own 120 s, Block A, so it was running while this was on screen):
 Bash command
 Create file x in the specified directory
 | touch /tmp/agents-spike/work/x
 Do you want to proceed?
 > 1. Yes
   2. Yes, and always allow access to /tmp/agents-spike/work from this project
   3. No
```

| Terminal answer | Hook process afterwards | Evidence |
|---|---|---|
| **Yes** (Bash) | **NOT ended.** Its `END` line is the script's own 120 s sleep running out, about 110 s after the answer (the tool ran and the turn finished meanwhile). | see block A |
| **Yes** (answering an `AskUserQuestion` option) | **NOT ended**, same (END at the script's own 120 s). | see block B |
| **Yes** (Bash that FAILS: `ls /nonexistent-spike-dir`, exit 1) | **NOT ended**, same (END at the script's own 120 s, 121.6 s after the request). `PostToolUseFailure` fired instead of `PostToolUse`. | see block G |
| **Esc** on an `AskUserQuestion` dialog | **Ended: SIGTERM**. No further event (no `Stop`, `PostToolUse`, `PostToolUseFailure`, `PermissionDenied`). The screen says `User declined to answer questions`. | see block H |
| **No** | **Ended: SIGTERM** within a fraction of a second of the answer. No further event fired at all until the next prompt (no `Stop`, `PostToolUse`, `PostToolUseFailure`, `PermissionDenied`). The screen says `Interrupted · What should Claude do instead?`. | see block C |
| **Esc** (cancel) | **Ended: SIGTERM**, same, no further event. | see block C |
| Hook `timeout` reached (spike used `"timeout": 5`) | **Ended: SIGTERM at exactly 5.0 s**; the terminal dialog stayed up and was answered normally afterwards (fail-open confirmed). | see block D |
| Claude Code quit gracefully (SIGTERM to `claude`) while the hook waits | Hook got SIGTERM, then `SessionEnd` fired 0.5 s later. | see block E |
| `claude` killed with SIGKILL while the hook waits | Hook **not killed**: it kept running to the script's own end (40 s here), BUT every write to its stderr failed from then on (broken socket; the first failed write came about 1 s after the kill, at the next one-second probe). A helper can therefore detect "Claude died" by writing to / polling its stderr or stdin and give up. | see block F |

Block A (Yes typed in the terminal about 8.5 s after the request). The tool ran, `PostToolUse` started 8.8 s after the request and `Stop` 1.3 s later, and the hook still ended only when the spike script's own 120 s sleep ran out:
```text
1795111259.957 START PermissionRequest pid=23414 ppid=23022
1795111268.744 START PostToolUse pid=23690 ppid=23022
1795111269.998 START Stop pid=23728 ppid=23022
1795111380.000 END PermissionRequest pid=23414 exit=0 (slept 120s to completion, no output)
```

Block B (answering the question in the terminal; `PostToolUse` 26.8 s after the request, the hook's END line came 121.5 s after the request, when the script's own 120 s sleep ran out):
```text
1795111440.721 START PermissionRequest pid=25232 ppid=23022
1795111467.490 START PostToolUse pid=25582 ppid=23022
1795111562.228 END PermissionRequest pid=25232 exit=0 (waited 120s to completion, no output)
```

Block C (No, then Esc):
```text
1795111633.491 START PermissionRequest pid=28789 ppid=28435
1795111644.146 SIGNAL TERM PermissionRequest pid=28789
1795111678.298 START PermissionRequest pid=29472 ppid=28435
1795111688.576 SIGNAL TERM PermissionRequest pid=29472
```

Block D (timeout 5):
```text
1795112021.224 START PermissionRequest pid=35165 ppid=34848
1795112026.222 SIGNAL TERM PermissionRequest pid=35165
```

Block E (graceful quit of Claude Code):
```text
1795111780.956 START PermissionRequest pid=31431 ppid=28435
1795111790.542 SIGNAL TERM PermissionRequest pid=31431
1795111791.052 START SessionEnd pid=31599 ppid=28435
```

Block F (SIGKILL of Claude Code at about 1795111865):
```text
1795111855.014 START PermissionRequest pid=32859 ppid=31749
1795111866.219 STDERR-WRITE-FAILED PermissionRequest at 11s
1795111895.940 END PermissionRequest pid=32859 exit=0 (waited 40s to completion, no output)
```

Block G (fix round 1: Yes typed in the terminal for a Bash command that fails; `PostToolUseFailure` registered with `"async": true`). The dialog offered only `1. Yes` and `2. No` for this command. `PostToolUseFailure` fired 5.8 s after the request (right after the Yes), `Stop` 1.8 s later, no `PostToolUse` for this call, and the permission hook's END line is again the script's own 120 s sleep running out. No `Notification` fired (the Yes came before the 6 s timer). The payload is in the fixtures (`PostToolUseFailure`: `tool_use_id`, `tool_name`, `tool_input`, `error`, `is_interrupt`, `duration_ms`; no `tool_response`).
```text
1795112864.614 START PermissionRequest pid=46213 ppid=45878
1795112870.462 START PostToolUseFailure pid=46418 ppid=45878
1795112872.224 START Stop pid=46457 ppid=45878
1795112986.218 END PermissionRequest pid=46213 exit=0 (waited 120s to completion, no output)
```

Block H (fix round 1: Esc on an `AskUserQuestion` dialog; the model had asked "Which fruit do you prefer? Apple / Pear"). Hook ended by SIGTERM the moment Esc was pressed; the only other event is the usual 6 s `Notification` that fired before. No `Stop`, no `PostToolUse`, no `PostToolUseFailure`, no `PermissionDenied`. The terminal then showed `User declined to answer questions` and the turn ended without a `Stop` event, so a card for a declined question is cleared by the hook ending, never by a later event until the next prompt.
```text
1795112901.411 START PermissionRequest pid=47004 ppid=45878
1795112907.417 START Notification pid=47094 ppid=45878
1795112913.501 SIGNAL TERM PermissionRequest pid=47004
```


**A late answer is ignored.** After a terminal Yes, the hook was still alive and printed a `deny` (message `late-deny-should-be-ignored`) 14 s after the request. Nothing happened: the command (which the model had started in the background) completed and created its file (`late-test` existed afterwards). Evidence below. Not tested: a late answer while a long FOREGROUND tool is still running (the model chose to background it).

```text
1795112117.902 START PermissionRequest pid=36572 ppid=36230
1795112118.435 START PostToolUse pid=36742 ppid=36230
1795112120.802 START Stop pid=36803 ppid=36230
1795112132.151 OUTPUT PermissionRequest (late, after 14s) {"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"late-deny-should-be-ignored"}}}
```


What does clear a card after a terminal **Yes**: `PostToolUse` of the same call when the tool succeeds (it fired right after the tool finished; the tool was a 0.2 s `touch`), `PostToolUseFailure` of the same call when the tool fails (tested in Block G; it replaces `PostToolUse` and carries `tool_use_id`, `tool_name` and `tool_input`, no `tool_response`), then `Stop`, `UserPromptSubmit`, `SessionEnd`. For a long foreground command both can only fire when the command ends: inferred, not tested. A tool interrupted by the person (`is_interrupt: true`) was not tested. `PermissionRequest` has no `tool_use_id`, so the match must use another key (see "What this changes").

## Item 2: what a question looks like to a hook

Asked the model to use `AskUserQuestion` ("Which colour do you prefer? Options: Red, Blue"). Three hook events fired for that one question, in this order:

1. `PreToolUse` (matcher `AskUserQuestion` matched) with the **full question and options** in `tool_input` and a `tool_use_id`. 0.2 s before the next one.
2. `PermissionRequest` with `tool_name: "AskUserQuestion"` and the **same `tool_input`** (questions, headers, options with label and description, `multiSelect`). It **blocks** like any other permission request; while it waited the terminal showed the question's option list.
3. `Notification` about 6 s later, with only `"message": "Claude needs your permission"`, `notification_type: "permission_prompt"`. **No question text, no options.** It is the same message as for an ordinary Bash permission.

```text
1795111440.509 START PreToolUse pid=25197 ppid=23022
1795111440.721 START PermissionRequest pid=25232 ppid=23022
1795111446.746 START Notification pid=25309 ppid=23022
```

Payloads are in the fixtures below (PreToolUse and PermissionRequest for AskUserQuestion, Notification). Answering in the terminal produced a `PostToolUse` for `AskUserQuestion` whose `tool_input` and `tool_response` both contain `"answers": {"<question text>": "<chosen label>"}` and `"annotations": {}`.

## Item 3: non-blocking reporting hooks, and their cost

`"async": true` on the `PostToolUse` command hook was accepted. The hook was made to sleep 6 s (control file) to see whether Claude waits for it:

- **async: true** (`settings.json`): `PostToolUse` hook started 1795111574.309, the next event (`Stop`) started 1795111575.665, 1.36 s later (the model's reply), while the hook ended at 1795111580.369 (ran 6.054 s). Claude did not wait.
- **no async** (`settings-sync.json`): `PostToolUse` hook started 1795111817.956 and ended 1795111824.016 (6.055 s); `Stop` only started at 1795111825.559, 7.60 s after the hook began. Claude waited for the hook.

```text
1795111574.309 START PostToolUse pid=27821 ppid=23022
1795111575.665 START Stop pid=27940 ppid=23022
1795111580.369 END PostToolUse pid=27821 exit=0 dur=6.054
1795111817.956 START PostToolUse pid=32211 ppid=31749
1795111824.016 END PostToolUse pid=32211 exit=0 dur=6.055
1795111825.559 START Stop pid=32389 ppid=31749
```

Note: the docs page as summarised by a fetch tool said `PostToolUse` cannot be async. Real Claude Code 2.1.287 behaves as above, so the empirical result is what counts; re-check on a Claude Code update.

Cost per call: every normal hook invocation in the logs (66 of them) lasted 33 to 47 ms wall time, mean 38 ms (`END ... dur=0.0xx`, measured inside the script between its own START and END timestamps, so it excludes bash startup and Claude's own spawn cost; the script starts `perl`, `ps` and `printf`, so the work inside a small compiled helper should be at or below this). Synchronous hooks add that to every tool call; async hooks add nothing to the wait. Because async works and costs the agent nothing, `PostToolUse` stays in Task 6's hook list.

## Item 4: the exact `deny` output

The hook printed (and nothing else) this on stdout and exited 0:

```json
{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"x"}}}
```

Result: the terminal showed `Denied by PermissionRequest hook`, the command did not run (no file), and the session transcript's tool result for that call is `{"content":"x","is_error":true}`. The model, asked to quote the tool result, replied `"x"`. So the `message` reaches the agent as the tool error text.

```text
1795111541.707 START PermissionRequest pid=27088 ppid=23022
1795111541.737 OUTPUT PermissionRequest {"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"x"}}}
1795111541.744 END PermissionRequest pid=27088 exit=0 (canned output)
```


A plain allow, `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}`, also worked (the command ran; terminal said `Allowed by PermissionRequest hook`) in interactive mode and in `claude -p`.

## Item 5 (bonus): answering `AskUserQuestion` with `updatedInput`

Asked "Which animal do you prefer? Options: Cat, Dog". The hook built its output from the stdin payload: the unchanged `tool_input` plus `answers` mapping each question's exact text to the chosen option label (it picked the second option), and returned it from the **`PermissionRequest`** hook:

```json
{"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow", "updatedInput": {"questions": [{"question": "Which animal do you prefer?", "header": "Animal", "options": [{"label": "Cat", "description": "A cat"}, {"label": "Dog", "description": "A dog"}], "multiSelect": false}], "answers": {"Which animal do you prefer?": "Dog"}}}}}
```

Result: **no terminal dialog was shown**; the terminal printed `User answered Claude's questions: Which animal do you prefer? -> Dog` and `Allowed by PermissionRequest hook`; the transcript's tool result is `Your questions have been answered: "Which animal do you prefer?"="Dog". You can now continue with these answers in mind.`; the model replied `You chose Dog.` No `Notification` fired (the hook answered before the 6 s timer).

```text
1795111513.045 START PermissionRequest pid=26422 ppid=23022
1795111513.097 OUTPUT PermissionRequest {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow", "updatedInput": {"questions": [{"question": "Which animal do you prefer?", "header": "Animal", "options": [{"label": "Cat", "description": "A cat"}, {"label": "Dog", "description": "A dog"}], "multiSelect": false}], "answers": {"Which animal do you prefer?": "Dog"}}}}}
1795111513.103 END PermissionRequest pid=26422 exit=0 (ask-answer output)
```

Not tested: `multiSelect: true`, several questions in one call, a free-text ("Type something") answer, and the same through a `PreToolUse` `updatedInput`. So the plan can treat "Island answers a question" as available for single-choice questions; the answer key is the question text, the value is the option label.

## Other facts the design needs

**Subagents.** Events caused by a subagent carry `agent_id` and `agent_type` in the payload (`PreToolUse`, `PermissionRequest`, `PostToolUse`, `SubagentStart`, `SubagentStop`); events of the main thread carry neither. `session_id` is the parent's (same value), so a subagent's request is labelled with the parent session by default. `Stop`, `Notification`, `UserPromptSubmit`, `SessionEnd` never carry agent fields. See fixtures. Also: `SubagentStop` fires for Claude Code's own internal helper forks with `agent_type: ""` (two of them after the turn); ignore those.

**Background work breaks "Stop = finished".** When the model starts a background subagent (or a background shell), the main turn pauses and a `Stop` fires with a non-empty `background_tasks` array (`status: running`). When the background task ends, Claude Code injects a `<task-notification>` prompt, which fires a **`UserPromptSubmit` (not typed by the person)**, and a final `Stop` follows with `background_tasks: []`. The "finished" banner must look at `background_tasks`; a `UserPromptSubmit` is not proof the person is at the keyboard.

**`Notification` timing and types.** `permission_prompt` fires about 6.0 s after the permission dialog appears (a timer, not immediate; it never fired when a hook answered at once). `idle_prompt` ("Claude is waiting for your input") fired exactly 60 s after a `Stop`.

**`PermissionRequest` has no `tool_use_id`** (the docs list one; 2.1.287 does not send it). `PreToolUse` (any tool) does, and it fires 0.2 s before the `PermissionRequest` of the same call with an identical `tool_input`. `PostToolUse` carries the `tool_use_id`, the same `tool_name` and (for `Bash`) a byte-identical `tool_input`; for `AskUserQuestion` its `tool_input` has `answers` and `annotations` added.

**Non-interactive `claude -p`.** There is NO field in the JSON payload that says "non-interactive" (the only payload difference seen is that `-p` payloads lack `scratchpad_dir`). The hook process's **environment** tells them apart, confirmed in fix round 1 with a clean, identical launch environment on both sides: `claude -p` was started by `launch_p.py`, which builds exactly the environment `driver.py` gives the interactive run (every `CLAUDE*`, `ANTHROPIC*`, `AI_AGENT` variable removed, `TERM=xterm-256color`, `COLUMNS=150`, `LINES=50`; the script printed `scrubbed env has CLAUDE/ANTHROPIC/AI_AGENT vars: []`), with stdin from `/dev/null`; the interactive run was started by `driver.py` on a pty. Both hooks dumped their whole environment (110 lines each, values of token-like variables redacted by the hook script) and the two dumps were compared with `diff`. The only differences:

| Variable in the hook's environment | `claude -p` (clean env) | interactive (clean env) |
|---|---|---|
| `CLAUDE_CODE_ENTRYPOINT` | `sdk-cli` | `cli` |
| `CLAUDE_CODE_SESSION_ATTENDED` | `0` | `1` |
| `CLAUDE_CODE_MESSAGING_SOCKET`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_PID` | per-process values | per-process values |

Everything else in the environment was identical, including `CLAUDECODE=1`, `CLAUDE_CODE_CHILD_SESSION=1`, `AI_AGENT=claude-code_2-1-287_harness`, `CLAUDE_PROJECT_DIR`. `CLAUDE_CODE_EXECPATH` and `CLAUDE_EFFORT` were present in NEITHER clean dump: they appeared only in the two earlier unscrubbed `-p` runs and are inherited from the spike harness (see "Launch environments"), so they are not variables Claude Code sets for hooks and must not be relied on. Result: `CLAUDE_CODE_ENTRYPOINT` (`cli` versus `sdk-cli`) and `CLAUDE_CODE_SESSION_ATTENDED` (`1` versus `0`) are the two real discriminators; the helper must read them from its own environment. In `-p`, `PermissionRequest` hooks DO fire and an `allow` from the hook worked (the file was created; that run was one of the earlier unscrubbed ones), so a request there can be answered. Other entrypoint values (desktop app, editor extensions, Agent SDK) were not tested, and neither was `-p` with a minimal environment (`env -i`).

Evidence, clean runs (the `diff` is `-p` on the left, interactive on the right; the hook script's own log lines follow). The `-p` run was `python3 launch_p.py "Reply with the single word ok."` (output `ok`), the interactive one `driver.py t7` followed by typing the same prompt and `/exit`:
```text
$ diff envdump/1795112795.264-UserPromptSubmit-45013.txt envdump/1795112814.832-UserPromptSubmit-45370.txt
50,51c50,51
< CLAUDE_CODE_ENTRYPOINT=sdk-cli
< CLAUDE_CODE_MESSAGING_SOCKET=/tmp/cc-socks/44975.sock
---
> CLAUDE_CODE_ENTRYPOINT=cli
> CLAUDE_CODE_MESSAGING_SOCKET=/tmp/cc-socks/45227.sock
53,55c53,55
< CLAUDE_CODE_SESSION_ATTENDED=0
< CLAUDE_CODE_SESSION_ID=af3139d6-c2bf-4571-ab5c-6b1bf84df859
< CLAUDE_PID=44975
---
> CLAUDE_CODE_SESSION_ATTENDED=1
> CLAUDE_CODE_SESSION_ID=d3a78a5b-df8d-4863-a6d6-ddd365503c80
> CLAUDE_PID=45227
```
```text
-p, clean env (CLAUDE*/ANTHROPIC*/AI_AGENT variables seen by the hook; both dumps have 110 lines in total):
AI_AGENT=claude-code_2-1-287_harness
CLAUDE_CODE_CHILD_SESSION=1
CLAUDE_CODE_ENTRYPOINT=sdk-cli
CLAUDE_CODE_MESSAGING_SOCKET=/tmp/cc-socks/44975.sock
CLAUDE_CODE_MESSAGING_TOKEN=<redacted>
CLAUDE_CODE_SESSION_ATTENDED=0
CLAUDE_CODE_SESSION_ID=af3139d6-c2bf-4571-ab5c-6b1bf84df859
CLAUDE_PID=44975
CLAUDE_PROJECT_DIR=/tmp/agents-spike/work
CLAUDECODE=1

interactive, clean env:
AI_AGENT=claude-code_2-1-287_harness
CLAUDE_CODE_CHILD_SESSION=1
CLAUDE_CODE_ENTRYPOINT=cli
CLAUDE_CODE_MESSAGING_SOCKET=/tmp/cc-socks/45227.sock
CLAUDE_CODE_MESSAGING_TOKEN=<redacted>
CLAUDE_CODE_SESSION_ATTENDED=1
CLAUDE_CODE_SESSION_ID=d3a78a5b-df8d-4863-a6d6-ddd365503c80
CLAUDE_PID=45227
CLAUDE_PROJECT_DIR=/tmp/agents-spike/work
CLAUDECODE=1
```
```text
1795112795.256 ENV UserPromptSubmit names=[CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDE_PROJECT_DIR AI_AGENT CLAUDE_CODE_SESSION_ATTENDED CLAUDE_CODE_SESSION_ID CLAUDE_CODE_MESSAGING_SOCKET CLAUDECODE ] entrypoint=[sdk-cli] attended=[0] child_session=[1] ai_agent=[claude-code_2-1-287_harness] claudecode=[1] effort=[UNSET] stdin_tty=n stdout_tty=n
1795112814.825 ENV UserPromptSubmit names=[CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDE_PROJECT_DIR AI_AGENT CLAUDE_CODE_SESSION_ATTENDED CLAUDE_CODE_SESSION_ID CLAUDE_CODE_MESSAGING_SOCKET CLAUDECODE ] entrypoint=[cli] attended=[1] child_session=[1] ai_agent=[claude-code_2-1-287_harness] claudecode=[1] effort=[UNSET] stdin_tty=n stdout_tty=n
```

Evidence, the two earlier UNSCRUBBED `-p` runs and the earlier interactive run (kept for the record; the `-p` line shows the inherited `CLAUDE_EFFORT` and `CLAUDE_CODE_EXECPATH`):
```text
1795111952.872 ENV UserPromptSubmit names=[CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_CODE_ENTRYPOINT CLAUDE_EFFORT CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDE_PROJECT_DIR AI_AGENT CLAUDE_CODE_SESSION_ATTENDED CLAUDE_CODE_EXECPATH CLAUDE_CODE_SESSION_ID CLAUDECODE CLAUDE_CODE_MESSAGING_SOCKET ] entrypoint=[sdk-cli] attended=[0] child_session=[1] ai_agent=[claude-code_2-1-287_harness] claudecode=[1] effort=[xhigh] stdin_tty=n stdout_tty=n
1795111972.144 ENV UserPromptSubmit names=[CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDE_PROJECT_DIR AI_AGENT CLAUDE_CODE_SESSION_ATTENDED CLAUDE_CODE_SESSION_ID CLAUDE_CODE_MESSAGING_SOCKET CLAUDECODE ] entrypoint=[cli] attended=[1] child_session=[1] ai_agent=[claude-code_2-1-287_harness] claudecode=[1] effort=[UNSET] stdin_tty=n stdout_tty=n
```


**Hook environment.** Names present in the hook's environment in the clean runs, all set by Claude Code: `CLAUDECODE`, `CLAUDE_CODE_ENTRYPOINT`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_CODE_SESSION_ATTENDED`, `CLAUDE_CODE_CHILD_SESSION`, `CLAUDE_PROJECT_DIR`, `CLAUDE_PID`, `AI_AGENT`, `CLAUDE_CODE_MESSAGING_SOCKET` and `CLAUDE_CODE_MESSAGING_TOKEN` (token value never logged). `CLAUDE_CODE_EXECPATH` and `CLAUDE_EFFORT` are NOT among them.

**Other payload details seen.** `permission_suggestions` (array of `addDirectories` / `setMode` suggestions) on `PermissionRequest`; `prompt_id` on every event (changes per turn, also for injected prompts); `tool_response` on `PostToolUse` (an object for Bash and `AskUserQuestion`; the docs call it `tool_output`, 2.1.287 sends `tool_response`); `duration_ms` on `PostToolUse` and `PostToolUseFailure`; `error`, `is_interrupt` on `PostToolUseFailure`; `last_assistant_message`, `stop_hook_active`, `background_tasks`, `session_crons` on `Stop`; `reason` on `SessionEnd` (`prompt_input_exit` after `/exit`, `other` for a killed or `-p` session); `transcript_path` is under the person's real `~/.claude/projects/<encoded cwd>/<session_id>.jsonl`.

## Gate (Step 7)

- Dialog visible while the hook waits: **yes**.
- Hook ended by a terminal answer: **No/Esc yes, Yes no.** The Yes case IS covered by the clearing events (`PostToolUse` of that call, or `PostToolUseFailure` when the tool fails, then `Stop`), and the No/Esc case (also Esc on an `AskUserQuestion`) is covered by the hook being ended (the helper's connection closes). So the Step 7 stop condition does not apply.
- Item 3 is good (async works), so `PostToolUse` stays in Task 6's hook list, and `PostToolUseFailure` (also `"async": true`) must be added to that list: without it a Yes'd request whose tool fails is only cleared by `Stop`.
- **Result: continue.** But the person should be shown the "What this changes" list, because several premises of the written design are contradicted in detail.

## What this changes for the plan (for the controller and the person; the design was not edited)

1. **Signal 1 is only half true.** Spec says the hook is ended once the person answers in the terminal. Real: ended on No/Esc/quit/timeout, NOT on Yes. After a terminal Yes the helper's connection stays open (in the runs until the script's own 120 s sleep ended; what Claude does at the configured 600 s was not tested), so the card must be cleared by `PostToolUse` (tool succeeded), `PostToolUseFailure` (tool failed) or `Stop`.
2. **The "same `tool_use_id`" clearing rule cannot work as written**, because `PermissionRequest` carries none. Workable keys: (a) match `PostToolUse` or `PostToolUseFailure` (both carry `tool_use_id`, `tool_name`, `tool_input`) to the card by `session_id` + `agent_id` (if any) + `tool_name` + equal `tool_input` (verified equal for Bash; for `AskUserQuestion` compare only questions); or (b) register `PreToolUse` with matcher `*` (reporting; whether `PreToolUse` can be async was not tested) to learn the `tool_use_id` 0.2 s before the request. Edit/Write `tool_input` equality was not tested.
3. **A long foreground tool leaves a stale card** after a terminal Yes (no event until the tool finishes, success or failure). Inferred, not tested. A late click on such a card is harmless (late answers are ignored, tested).
4. **Questions come from `PermissionRequest` (`tool_name == "AskUserQuestion"`), not from `Notification`.** `Notification` never carries question text or options, so the spec lines "Only a question notification makes a question card" and "`Notification` (for questions)" in phase 1 events do not hold: ignore `Notification` completely. No extra `PreToolUse AskUserQuestion` hook is needed (it only adds `tool_use_id`).
5. **Island can answer single-choice questions** (item 5 is yes), so the "Non-goals" note "unless the spike shows it works; then it is an upgrade" applies; the jump link becomes the fallback.
6. **The "finished" banner must use `background_tasks`** (empty = really finished) and must not treat `UserPromptSubmit` as the person typing (injected `<task-notification>` prompts fire it).
7. **Detecting `claude -p`:** read `CLAUDE_CODE_ENTRYPOINT` (`cli` interactive, `sdk-cli` for `-p`) and `CLAUDE_CODE_SESSION_ATTENDED` (`1` / `0`) in the helper's own environment and send them with the event; the payload has no field. Verified in a clean-environment run on both sides (fix round 1); other entrypoints (desktop app, editor extensions, Agent SDK) were not tested, so treat any value other than `cli` with `ATTENDED=1` as "unknown", not as "non-interactive". Requests from `-p` can be answered, so the spec's "only if a request there can actually be answered" test passes; whether to show them is a product call.
8. **Helper liveness:** a hook of a SIGKILLed Claude is not killed and keeps running to the script's own end, but its stdin/stdout/stderr sockets break; the helper should poll them (or write to stderr) and exit with no decision.
9. **`timeout` is in seconds and fails open** (verified): the 10 minute value is `600`.

## Real payloads (fixtures for Tasks 1 and 3)

Every payload below was copied from `log.txt` unchanged except for path rewriting and cutting: the scratch folder in `cwd` and in command strings is shortened to `/tmp/agents-spike` (`cwd` becomes `/tmp/agents-spike/work`), `transcript_path` (`~/.claude/projects/<encoded cwd>/<session>.jsonl`) becomes `/Users/USER/.claude/projects/-tmp-agents-spike-work/<session>.jsonl`, `scratchpad_dir` becomes `/tmp/claude-501/-tmp-agents-spike-work/<session>/scratchpad`, and a few very long strings are cut where marked. Real values are longer absolute paths; only their shape matters. Key order is as received. Sessions are Haiku 4.5, Claude Code 2.1.287. Where an event has several shapes, each is shown.

### Interactive session, main thread

#### UserPromptSubmit
```json
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "66568ccc-952f-48df-b8b3-fe3c846101aa",
  "permission_mode": "default",
  "hook_event_name": "UserPromptSubmit",
  "prompt": "Use the Bash tool to run exactly this command and nothing else: touch /tmp/agents-spike/work/x"
}
```

#### PreToolUse (matcher `AskUserQuestion`)
```json
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "13b7486d-9984-46a1-886b-e07e86911838",
  "permission_mode": "default",
  "hook_event_name": "PreToolUse",
  "tool_name": "AskUserQuestion",
  "tool_input": {
    "questions": [
      {
        "question": "Which colour do you prefer?",
        "header": "Color",
        "options": [
          {
            "label": "Red",
            "description": "The color red"
          },
          {
            "label": "Blue",
            "description": "The color blue"
          }
        ],
        "multiSelect": false
      }
    ]
  },
  "tool_use_id": "toolu_01LTCne2Ww9VGPHXG25kBp4L"
}
```

#### PreToolUse (Bash, from the `"matcher": "*"` variant)
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "45a28c23-3f39-4efa-aa53-41a13f3cbba9",
  "permission_mode": "default",
  "hook_event_name": "PreToolUse",
  "tool_name": "Bash",
  "tool_input": {
    "command": "touch /tmp/agents-spike/work/d1",
    "description": "Create empty file d1 in the work directory"
  },
  "tool_use_id": "toolu_01WLR94sUv2JfGR5vNzKgApq"
}
```

#### PermissionRequest (Bash)
```json
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "66568ccc-952f-48df-b8b3-fe3c846101aa",
  "permission_mode": "default",
  "hook_event_name": "PermissionRequest",
  "tool_name": "Bash",
  "tool_input": {
    "command": "touch /tmp/agents-spike/work/x",
    "description": "Create file x in the specified directory"
  },
  "permission_suggestions": [
    {
      "type": "addDirectories",
      "directories": [
        "/tmp/agents-spike/work"
      ],
      "destination": "session"
    },
    {
      "type": "setMode",
      "mode": "acceptEdits",
      "destination": "session"
    }
  ]
}
```

#### PermissionRequest (AskUserQuestion)
```json
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "13b7486d-9984-46a1-886b-e07e86911838",
  "permission_mode": "default",
  "hook_event_name": "PermissionRequest",
  "tool_name": "AskUserQuestion",
  "tool_input": {
    "questions": [
      {
        "question": "Which colour do you prefer?",
        "header": "Color",
        "options": [
          {
            "label": "Red",
            "description": "The color red"
          },
          {
            "label": "Blue",
            "description": "The color blue"
          }
        ],
        "multiSelect": false
      }
    ]
  }
}
```

#### Notification (permission_prompt, ~6 s after the dialog opened)
```json
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "66568ccc-952f-48df-b8b3-fe3c846101aa",
  "hook_event_name": "Notification",
  "message": "Claude needs your permission",
  "notification_type": "permission_prompt"
}
```

#### Notification (idle_prompt, 60 s after a Stop)
```json
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "66568ccc-952f-48df-b8b3-fe3c846101aa",
  "hook_event_name": "Notification",
  "message": "Claude is waiting for your input",
  "notification_type": "idle_prompt"
}
```

#### PostToolUse (Bash)
```json
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "66568ccc-952f-48df-b8b3-fe3c846101aa",
  "permission_mode": "default",
  "hook_event_name": "PostToolUse",
  "tool_name": "Bash",
  "tool_input": {
    "command": "touch /tmp/agents-spike/work/x",
    "description": "Create file x in the specified directory"
  },
  "tool_response": {
    "stdout": "",
    "stderr": "",
    "interrupted": false,
    "isImage": false,
    "noOutputExpected": true
  },
  "tool_use_id": "toolu_016ELD1AMY46ZoqzVMswzpzZ",
  "duration_ms": 214
}
```

#### PostToolUse (AskUserQuestion, answered in the terminal)
```json
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "13b7486d-9984-46a1-886b-e07e86911838",
  "permission_mode": "default",
  "hook_event_name": "PostToolUse",
  "tool_name": "AskUserQuestion",
  "tool_input": {
    "questions": [
      {
        "question": "Which colour do you prefer?",
        "header": "Color",
        "options": [
          {
            "label": "Red",
            "description": "The color red"
          },
          {
            "label": "Blue",
            "description": "The color blue"
          }
        ],
        "multiSelect": false
      }
    ],
    "answers": {
      "Which colour do you prefer?": "Red"
    },
    "annotations": {}
  },
  "tool_response": {
    "questions": [
      {
        "question": "Which colour do you prefer?",
        "header": "Color",
        "options": [
          {
            "label": "Red",
            "description": "The color red"
          },
          {
            "label": "Blue",
            "description": "The color blue"
          }
        ],
        "multiSelect": false
      }
    ],
    "answers": {
      "Which colour do you prefer?": "Red"
    },
    "annotations": {}
  },
  "tool_use_id": "toolu_01LTCne2Ww9VGPHXG25kBp4L",
  "duration_ms": 0
}
```

#### PostToolUseFailure (Bash that exits non-zero, after a terminal Yes; fires instead of PostToolUse)
```json
{
  "session_id": "10afa5ba-37fa-4c03-8d57-4fc7d5a7aec0",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/10afa5ba-37fa-4c03-8d57-4fc7d5a7aec0.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/10afa5ba-37fa-4c03-8d57-4fc7d5a7aec0/scratchpad",
  "prompt_id": "d5b301a6-06bd-436a-9b7a-111886b862dd",
  "permission_mode": "default",
  "hook_event_name": "PostToolUseFailure",
  "tool_name": "Bash",
  "tool_input": {
    "command": "ls /nonexistent-spike-dir",
    "description": "Check if the directory exists"
  },
  "tool_use_id": "toolu_01CBJwd13RpvmG88nLkCKFNW",
  "error": "Exit code 1\nls: /nonexistent-spike-dir: No such file or directory",
  "is_interrupt": false,
  "duration_ms": 206
}
```
#### Stop
```json
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "66568ccc-952f-48df-b8b3-fe3c846101aa",
  "permission_mode": "default",
  "hook_event_name": "Stop",
  "stop_hook_active": false,
  "last_assistant_message": "Done. File `x` created.",
  "background_tasks": [],
  "session_crons": []
}
```

#### SessionEnd (after `/exit`)
```json
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "54f9b0c0-4374-47eb-853c-30186335d4c9",
  "hook_event_name": "SessionEnd",
  "reason": "prompt_input_exit"
}
```


### Subagent (and background work)

#### PreToolUse (the Agent tool call in the main thread)
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1666c345-021d-4fe6-a3d4-3b2544eb10c1",
  "permission_mode": "default",
  "hook_event_name": "PreToolUse",
  "tool_name": "Agent",
  "tool_input": {
    "description": "Run touch command and reply with done",
    "prompt": "Use the Bash tool to run exactly this command: touch /tmp/agents-spike/work/sub1\n\nAfter the command completes, reply with the single word: done"
  },
  "tool_use_id": "toolu_013mqabF5dmNpKiMWiimJAyH"
}
```

#### PostToolUse (the Agent tool call; returns at once because the agent was backgrounded)
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1666c345-021d-4fe6-a3d4-3b2544eb10c1",
  "permission_mode": "default",
  "hook_event_name": "PostToolUse",
  "tool_name": "Agent",
  "tool_input": {
    "description": "Run touch command and reply with done",
    "prompt": "Use the Bash tool to run exactly this command: touch /tmp/agents-spike/work/sub1\n\nAfter the command completes, reply with the single word: done"
  },
  "tool_response": "{\"isAsync\": true, \"status\": \"async_launched\", \"agentId\": \"a0beb706052f29acd\", \"description\": \"Run touch command and reply with done\", \"resolvedModel\": \"claude-haiku-4-5-20251001\", \"prompt\": \"Use the Bash tool to run exactly this command: touch /tmp/agents-spik...[truncated by this report]",
  "tool_use_id": "toolu_013mqabF5dmNpKiMWiimJAyH",
  "duration_ms": 4
}
```

#### SubagentStart
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1666c345-021d-4fe6-a3d4-3b2544eb10c1",
  "agent_id": "a0beb706052f29acd",
  "agent_type": "general-purpose",
  "hook_event_name": "SubagentStart"
}
```

#### Stop (main turn paused while the background agent runs: `background_tasks` is not empty)
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1666c345-021d-4fe6-a3d4-3b2544eb10c1",
  "permission_mode": "default",
  "hook_event_name": "Stop",
  "stop_hook_active": false,
  "last_assistant_message": "Agent launched and working in the background. I'll wait for it to complete and report back what it says.",
  "background_tasks": [
    {
      "id": "a0beb706052f29acd",
      "type": "subagent",
      "status": "running",
      "description": "Run touch command and reply with done",
      "agent_type": "general-purpose"
    }
  ],
  "session_crons": []
}
```

#### PreToolUse (inside the subagent: has `agent_id` and `agent_type`)
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1666c345-021d-4fe6-a3d4-3b2544eb10c1",
  "permission_mode": "default",
  "agent_id": "a0beb706052f29acd",
  "agent_type": "general-purpose",
  "hook_event_name": "PreToolUse",
  "tool_name": "Bash",
  "tool_input": {
    "command": "touch /tmp/agents-spike/work/sub1",
    "description": "Create the file sub1"
  },
  "tool_use_id": "toolu_01MgH9XUhYgHaYr7AC2nXk4s"
}
```

#### PermissionRequest (inside the subagent)
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1666c345-021d-4fe6-a3d4-3b2544eb10c1",
  "permission_mode": "default",
  "agent_id": "a0beb706052f29acd",
  "agent_type": "general-purpose",
  "hook_event_name": "PermissionRequest",
  "tool_name": "Bash",
  "tool_input": {
    "command": "touch /tmp/agents-spike/work/sub1",
    "description": "Create the file sub1"
  },
  "permission_suggestions": [
    {
      "type": "addDirectories",
      "directories": [
        "/tmp/agents-spike/work"
      ],
      "destination": "session"
    },
    {
      "type": "setMode",
      "mode": "acceptEdits",
      "destination": "session"
    }
  ]
}
```

#### PostToolUse (inside the subagent)
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1666c345-021d-4fe6-a3d4-3b2544eb10c1",
  "permission_mode": "default",
  "agent_id": "a0beb706052f29acd",
  "agent_type": "general-purpose",
  "hook_event_name": "PostToolUse",
  "tool_name": "Bash",
  "tool_input": {
    "command": "touch /tmp/agents-spike/work/sub1",
    "description": "Create the file sub1"
  },
  "tool_response": {
    "stdout": "",
    "stderr": "",
    "interrupted": false,
    "isImage": false,
    "noOutputExpected": true
  },
  "tool_use_id": "toolu_01MgH9XUhYgHaYr7AC2nXk4s",
  "duration_ms": 171
}
```

#### SubagentStop
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1666c345-021d-4fe6-a3d4-3b2544eb10c1",
  "permission_mode": "default",
  "agent_id": "a0beb706052f29acd",
  "agent_type": "general-purpose",
  "hook_event_name": "SubagentStop",
  "stop_hook_active": false,
  "agent_transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/subagents/agent-a0beb706052f29acd.jsonl",
  "last_assistant_message": "done",
  "background_tasks": [
    {
      "id": "a0beb706052f29acd",
      "type": "subagent",
      "status": "running",
      "description": "Run touch command and reply with done",
      "agent_type": "general-purpose"
    }
  ],
  "session_crons": []
}
```

#### UserPromptSubmit (injected `<task-notification>`, not typed by the person)
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1de76af4-52ad-4a59-a990-716e15f82f97",
  "permission_mode": "default",
  "hook_event_name": "UserPromptSubmit",
  "prompt": "<task-notification>\n<task-id>a0beb706052f29acd</task-id>\n<tool-use-id>toolu_013mqabF5dmNpKiMWiimJAyH</tool-use-id>\n<output-file>/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/tasks/a0beb706052f29acd.output</output-file>\n<status>com...[truncated by this report]"
}
```

#### Stop (really finished: `background_tasks` empty)
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1de76af4-52ad-4a59-a990-716e15f82f97",
  "permission_mode": "default",
  "hook_event_name": "Stop",
  "stop_hook_active": false,
  "last_assistant_message": "The agent completed its task and said: **done**",
  "background_tasks": [],
  "session_crons": []
}
```

#### SubagentStop of an internal helper fork (`agent_type` is an empty string)
```json
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/scratchpad",
  "prompt_id": "1de76af4-52ad-4a59-a990-716e15f82f97",
  "permission_mode": "default",
  "agent_id": "a5ad6e418270829cf",
  "agent_type": "",
  "hook_event_name": "SubagentStop",
  "stop_hook_active": false,
  "agent_transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885/subagents/agent-a5ad6e418270829cf.jsonl",
  "last_assistant_message": "(Waiting for agent to complete before suggesting next action.)",
  "background_tasks": [],
  "session_crons": []
}
```


### Non-interactive `claude -p` (note: no `scratchpad_dir`)

#### UserPromptSubmit
```json
{
  "session_id": "5616cf61-8285-4947-bbb0-c98e6908e8f1",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/5616cf61-8285-4947-bbb0-c98e6908e8f1.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "prompt_id": "ec25b678-b37c-4152-a491-48694944a4ba",
  "permission_mode": "default",
  "hook_event_name": "UserPromptSubmit",
  "prompt": "Use the Bash tool to run exactly this command and nothing else: touch /tmp/agents-spike/work/p1 . Then reply with the word ok."
}
```

#### PermissionRequest
```json
{
  "session_id": "5616cf61-8285-4947-bbb0-c98e6908e8f1",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/5616cf61-8285-4947-bbb0-c98e6908e8f1.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "prompt_id": "ec25b678-b37c-4152-a491-48694944a4ba",
  "permission_mode": "default",
  "hook_event_name": "PermissionRequest",
  "tool_name": "Bash",
  "tool_input": {
    "command": "touch /tmp/agents-spike/work/p1",
    "description": "Create empty file p1"
  },
  "permission_suggestions": [
    {
      "type": "addDirectories",
      "directories": [
        "/tmp/agents-spike/work"
      ],
      "destination": "session"
    },
    {
      "type": "setMode",
      "mode": "acceptEdits",
      "destination": "session"
    }
  ]
}
```

#### Stop
```json
{
  "session_id": "5616cf61-8285-4947-bbb0-c98e6908e8f1",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/5616cf61-8285-4947-bbb0-c98e6908e8f1.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "prompt_id": "ec25b678-b37c-4152-a491-48694944a4ba",
  "permission_mode": "default",
  "hook_event_name": "Stop",
  "stop_hook_active": false,
  "last_assistant_message": "ok",
  "background_tasks": [],
  "session_crons": []
}
```

#### SessionEnd
```json
{
  "session_id": "5616cf61-8285-4947-bbb0-c98e6908e8f1",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/5616cf61-8285-4947-bbb0-c98e6908e8f1.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "prompt_id": "ec25b678-b37c-4152-a491-48694944a4ba",
  "hook_event_name": "SessionEnd",
  "reason": "other"
}
```


## Not tested / limits

- Only Haiku 4.5, Claude Code 2.1.287 (an update was offered by the TUI), macOS, Terminal driven through a pty. Desktop app and editor extensions not run.
- `PermissionDenied` never fired (registered in the terminal No/Esc, Esc-on-question and subagent runs, not in the hook-deny run), so its payload is unknown. `PostToolUseFailure` was tested only for one failing Bash command after a terminal Yes (exit code 1); not tested: a tool interrupted by the person (`is_interrupt: true`), a failing tool when Island/the hook answered, other failing tools, a failing tool run in a subagent.
- Not tested: whether Claude kills a Yes'd `PermissionRequest` hook at the configured `timeout` of 600 s (the hook always ended at the spike script's own 120 s sleep first); the dialog option "Yes, and always allow" (never chosen); `-p` with a minimal environment (`env -i`); `PreToolUse` as an async hook.
- Late answer while a long foreground tool runs; `AskUserQuestion` with `multiSelect`, several questions, or a free-text answer; `PreToolUse` `updatedInput` variant; Edit/Write `tool_input` equality between `PermissionRequest` and `PostToolUse`.
- The hook-config `args` (exec form) field listed in the docs was not tried; the spike used a plain command string.


## End-to-end (Task 11, real Claude Code 2.1.323, real island-hook, stand-in server)

Run 2026-11-28. Real interactive Claude Code `2.1.323` (the spike used 2.1.287), `--model haiku`, the real `island-hook` binary (debug build of this tree), and a small Python stand-in for Island's socket (one JSON line in, one reply line out, per `AgentWire.swift`). No Island window was involved. Every run was `claude --settings <scratch>/settings-<x>.json --model haiku --permission-mode default --strict-mcp-config --mcp-config '{"mcpServers":{}}'` from a scratch folder, driven through a Python pty (every `CLAUDE*`, `ANTHROPIC*`, `AI_AGENT` variable removed from the launch environment, as in the spike). The settings files were generated with exactly the commands `ClaudeSettingsEditor.connect` writes: `<helper> --socket /tmp/isl-e2e-XXXXXXXX/s --event <E> [--blocking --timeout 600] --managed-by-island`, `timeout: 600` on `PermissionRequest`, `async: true` on the other five. The socket folder was 0700 and the socket 0600. The person's own hooks in `~/.claude/settings.json` ran alongside (the TUI showed "1/2" hooks); none interfered. Paths below are shown as `/Users/USER/...` or `<scratch>`.

| # | Scenario | Result | Evidence (stand-in log, `+` is seconds since the prompt was sent) |
|---|---|---|---|
| a | Bash `touch <scratch>/allowed.txt`, stand-in replies ALLOW | **PASS** | `+2.71 PermissionRequest blocking=true attended=true` then `reply allow` in the same instant, `+3.18 PostToolUse`, `+4.21 Stop`. The file was created; the terminal said `Allowed by PermissionRequest hook`; no key was sent. SURPRISE: the dialog `Do you want to proceed? 1. Yes ...` WAS drawn (same ~0.1 s sampling window as the reply) and dismissed by the hook's answer; in 2.1.287 no dialog was seen. See "Surprises". |
| b | Same, stand-in replies DENY ("Denied from Island") | **PASS** | `reply deny message="Denied from Island"`; `denied.txt` NOT created; the terminal said `Denied by PermissionRequest hook`; the model's reply (and the `Stop` payload's `last_assistant_message`) was `Denied from Island`. No `PostToolUse` fired for the denied call. |
| c | One-part pick-one `AskUserQuestion` ("Which colour do you prefer?", Red / Blue), stand-in replies ANSWER = the second option | **PASS** | Payload `questions: [["Which colour do you prefer?", ["Red","Blue"], false]]`, `reply decision=answer answer=Blue`; the terminal printed `User answered Claude's questions: Which colour do you prefer? -> Blue` and `Allowed by PermissionRequest hook`; the model said `You chose blue.`; `PostToolUse` for `AskUserQuestion` followed. The question dialog was also drawn for an instant, as in (a). |
| d | NO SERVER (socket file missing) | **PASS** | The helper found nothing to connect to and exited at once (no `island-hook` process left); the normal dialog appeared at +2.6 s and stayed; Enter on `1. Yes` in the terminal ran the tool (`d-file.txt` created). |
| e | Stand-in HANGS (never replies), then is killed (SIGKILL) | **PASS** | `PermissionRequest` then `hanging`; one helper process alive; the dialog was already up (+3.2 s). Killing the stand-in made the helper exit 0.10 s later with no output; the dialog stayed on screen; Enter on Yes in the terminal ran the tool (`e-file.txt` created). |
| f | Stand-in HANGS, the person answers YES in the terminal | **PASS** | Dialog up at +3.2 s while the helper waits; Enter on Yes; tool ran (`f-file.txt`); the stand-in then received `PostToolUse` (+4.0 s) and `Stop` (+5.4 s) with the SAME `session_id` as the request (`49d6fc6f-...`). The request's helper was NOT ended by the Yes (still alive after the turn ended). With Claude Code kept open and idle, it exited by itself at +597.3 s after the request, which is the helper's own wait of `timeout - margin` = 595 s after it started (stand-in log: `peer-closed` at +597.3); when Claude Code was quit instead, the helper was ended at that moment (`peer-closed` at `/exit`). Variant f2 (stand-in applies the controller's rule and replies "none" to the waiting connection when the clearing `PostToolUse` arrives): the helper was gone within 2.3 s of the Yes, tool ran, Claude never stalled. |
| g | Reporting events | **PASS** | `UserPromptSubmit`, `Stop` and `SessionEnd` (reason `prompt_input_exit`) arrived with `blocking=false`, `attended=true`, `timeoutSeconds=600`; `PostToolUse` too. `Stop` carried `transcript_path` of the shape `/Users/USER/.claude/projects/<encoded cwd>/<session_id>.jsonl` (checked by shape only: the path was NOT opened or stat'ed, because the rule for this task is never to touch `~/.claude`; reading its title is covered by `SessionLabelTests`). `last_assistant_message` was present and `background_tasks` empty. |
| h | `claude -p "say hi"`, and `claude -p` with a Bash `touch` | **PASS** | Every event (`UserPromptSubmit`, `PermissionRequest`, `Stop`, `SessionEnd`) arrived with `attended=false` (the helper read `CLAUDE_CODE_ENTRYPOINT=sdk-cli` / `CLAUDE_CODE_SESSION_ATTENDED=0`). For the blocking `PermissionRequest` the stand-in (controller rule) replied `none` at once; `claude -p` finished in 6.4 s with exit 0, did not stall, did not run the tool (file not created) and told the model's user the command needed approval. `say hi` finished in 3.8 s. |

Counts: 8 scenarios, 8 PASS, 0 FAIL, 0 NOT RUN (e and f also had the variants described).

**What could NOT be tested without Island's window.** The banner over the notch, the real Allow / Deny / option clicks (including the 0.7 s answer gate), the first click on the non-key panel, hover-open of the island, hover-hold of the banner countdown, keyboard behaviour (Return must not allow), Mission Control and calendar-alert deferral, the "finished" banner and its 20 s / not-frontmost rules, the Agents tab and its Connect / Disconnect writing the real settings file, `terminalBundleID` of a real terminal (see below), and Island's own socket server (a Python stand-in answered here, so the helper's side of the protocol and Claude Code's reading of the helper's output were tested, not `AgentSocketServer` against a real helper; that pairing is covered by the Swift tests).

**Surprises.**
1. **Claude Code 2.1.323 draws the permission dialog even when a hook answers at once.** In (a), (b) and (c) the dialog text appeared in the same ~0.1 s window as the hook's reply, then the hook's decision dismissed it (`Allowed by / Denied by PermissionRequest hook`). The spike (2.1.287) saw no dialog in that case. Consequence: a click in Island races a dialog that is already on screen in the terminal; the result was still right every time (the hook's answer won), but the "terminal is not touched" wording should not promise that no dialog ever flashes.
2. The version moved from 2.1.287 to 2.1.323 between the spike and this run. The hook payload shapes, the `deny` / `allow` / `updatedInput` outputs, async reporting hooks, and `attended` detection all still worked unchanged.
3. After a terminal Yes the waiting helper really does stay alive until its own 595 s wait ends (or Claude Code quits); Claude Code did not kill it at the configured 600 s first, because the helper's margin is shorter. This answers the spike's open question for the idle-session case. In Island the controller's "none" on the clearing event ends it at once (variant f2).
4. `terminalBundleID` came out as `com.apple.dt.Xcode` in every run: the helper walked up the parent processes of this agent's own environment (launched from Xcode's Python), not a terminal. In a real run from Terminal / iTerm it will be that app; only the walk's mechanism was exercised.
5. The stand-in's own log showed one `Bad file descriptor` in f2 (its own thread closing a socket it had just answered); a stand-in artifact, not a helper problem.
