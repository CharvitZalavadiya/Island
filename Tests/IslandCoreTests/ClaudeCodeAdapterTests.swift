import Foundation
import Testing
@testable import IslandCore

// The Claude Code adapter: what Island makes of a hook payload, and the exact JSON it hands back.
// The fixtures are REAL payloads from Claude Code 2.1.287 (docs/superpowers/specs/2026-11-19-agents-spike-results.md),
// key order and nesting as received, with the paths shortened. Only the Edit and the several-parts fixtures are made
// up (the spike never saw them), and each says so.

// MARK: Fixtures

private let fixtureSession = "612a3ffe-f7de-49bc-96bc-cf5d42a1a729"
private let fixtureTranscript = "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl"
private let fixtureCwd = "/tmp/agents-spike/work"
private let terminalApp = "com.apple.Terminal"

private let bashPermissionRequest = #"""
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
      "directories": ["/tmp/agents-spike/work"],
      "destination": "session"
    },
    {
      "type": "setMode",
      "mode": "acceptEdits",
      "destination": "session"
    }
  ]
}
"""#

/// The same Bash request as seen inside a subagent (it carries `agent_id` and `agent_type`).
private let subagentBashPermissionRequest = #"""
{
  "session_id": "0427158e-8856-4dca-8ef3-93fbf59ca885",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/0427158e-8856-4dca-8ef3-93fbf59ca885.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "prompt_id": "1666c345-021d-4fe6-a3d4-3b2544eb10c1",
  "permission_mode": "default",
  "agent_id": "a0beb706052f29acd",
  "agent_type": "general-purpose",
  "hook_event_name": "PermissionRequest",
  "tool_name": "Bash",
  "tool_input": {
    "command": "touch /tmp/agents-spike/work/sub1",
    "description": "Create the file sub1"
  }
}
"""#

/// Made up (the spike never asked for an Edit), but shaped like Claude Code's Edit tool input.
private let editPermissionRequest = #"""
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "cwd": "/tmp/agents-spike/work",
  "hook_event_name": "PermissionRequest",
  "tool_name": "Edit",
  "tool_input": {
    "file_path": "/tmp/agents-spike/work/main.swift",
    "old_string": "let a = 1",
    "new_string": "let a = 2"
  }
}
"""#

private let colourQuestionRequest = #"""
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
          { "label": "Red", "description": "The color red" },
          { "label": "Blue", "description": "The color blue" }
        ],
        "multiSelect": false
      }
    ]
  }
}
"""#

/// The request the spike answered (item 5): its output is `animalAnswerOutput` below.
private let animalQuestionRequest = #"""
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "cwd": "/tmp/agents-spike/work",
  "hook_event_name": "PermissionRequest",
  "tool_name": "AskUserQuestion",
  "tool_input": {
    "questions": [{"question": "Which animal do you prefer?", "header": "Animal", "options": [{"label": "Cat", "description": "A cat"}, {"label": "Dog", "description": "A dog"}], "multiSelect": false}]
  }
}
"""#

/// Copied from the spike's item 5: the hook output that made Claude Code skip the dialog and tell the model "Dog".
private let animalAnswerOutput = #"""
{"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow", "updatedInput": {"questions": [{"question": "Which animal do you prefer?", "header": "Animal", "options": [{"label": "Cat", "description": "A cat"}, {"label": "Dog", "description": "A dog"}], "multiSelect": false}], "answers": {"Which animal do you prefer?": "Dog"}}}}}
"""#

/// Not tested by the spike (multi-select); the colour question with `multiSelect` turned on.
private let multiSelectQuestionRequest = colourQuestionRequest.replacingOccurrences(of: #""multiSelect": false"#, with: #""multiSelect": true"#)

/// Not tested by the spike (several parts in one call): two pick-one questions.
private let severalPartsQuestionRequest = #"""
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "cwd": "/tmp/agents-spike/work",
  "hook_event_name": "PermissionRequest",
  "tool_name": "AskUserQuestion",
  "tool_input": {
    "questions": [
      { "question": "Which colour?", "header": "Color", "options": [{ "label": "Red", "description": "r" }, { "label": "Blue", "description": "b" }], "multiSelect": false },
      { "question": "Which size?", "header": "Size", "options": [{ "label": "Small", "description": "s" }, { "label": "Large", "description": "l" }], "multiSelect": false }
    ]
  }
}
"""#

private let bashPostToolUse = #"""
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
"""#

private let questionPostToolUse = #"""
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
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
          { "label": "Red", "description": "The color red" },
          { "label": "Blue", "description": "The color blue" }
        ],
        "multiSelect": false
      }
    ],
    "answers": { "Which colour do you prefer?": "Red" },
    "annotations": {}
  },
  "tool_response": { "answers": { "Which colour do you prefer?": "Red" }, "annotations": {} },
  "tool_use_id": "toolu_01LTCne2Ww9VGPHXG25kBp4L",
  "duration_ms": 0
}
"""#

private let bashPostToolUseFailure = #"""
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
"""#

private let stopFinished = #"""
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
"""#

/// A Stop while a background subagent still runs: the turn is only paused.
private let stopWithBackgroundTasks = #"""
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
"""#

private let userPromptSubmit = #"""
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
"""#

private let sessionEnd = #"""
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "scratchpad_dir": "/tmp/claude-501/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729/scratchpad",
  "prompt_id": "54f9b0c0-4374-47eb-853c-30186335d4c9",
  "hook_event_name": "SessionEnd",
  "reason": "prompt_input_exit"
}
"""#

private let permissionPromptNotification = #"""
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
"""#

private let idlePromptNotification = #"""
{
  "session_id": "612a3ffe-f7de-49bc-96bc-cf5d42a1a729",
  "transcript_path": "/Users/USER/.claude/projects/-tmp-agents-spike-work/612a3ffe-f7de-49bc-96bc-cf5d42a1a729.jsonl",
  "cwd": "/tmp/agents-spike/work",
  "prompt_id": "66568ccc-952f-48df-b8b3-fe3c846101aa",
  "hook_event_name": "Notification",
  "message": "Claude is waiting for your input",
  "notification_type": "idle_prompt"
}
"""#

/// Every (hook event, payload) pair above that is expected to make an event when the run is attended.
private let attendedFixtures: [(hook: String, payload: String)] = [
    ("PermissionRequest", bashPermissionRequest),
    ("PermissionRequest", subagentBashPermissionRequest),
    ("PermissionRequest", editPermissionRequest),
    ("PermissionRequest", colourQuestionRequest),
    ("PermissionRequest", multiSelectQuestionRequest),
    ("PostToolUse", bashPostToolUse),
    ("PostToolUse", questionPostToolUse),
    ("PostToolUseFailure", bashPostToolUseFailure),
    ("Stop", stopFinished),
    ("Stop", stopWithBackgroundTasks),
    ("UserPromptSubmit", userPromptSubmit),
    ("SessionEnd", sessionEnd),
]

// MARK: Helpers

private func bytes(_ text: String) -> Data { Data(text.utf8) }

private func mapped(_ hook: String, _ payload: String, app: String? = terminalApp, attended: Bool = true) -> AgentEvent? {
    ClaudeCodeAdapter.event(hookEvent: hook, payload: bytes(payload), terminalBundleID: app, attended: attended)
}

/// What a hook output says, as a dictionary, so the comparison does not depend on key order or spacing.
private func parsed(_ data: Data?) -> NSDictionary? {
    guard let data, let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
    return object as? NSDictionary
}

private func parsed(_ text: String) -> NSDictionary? { parsed(bytes(text)) }

private func output(_ decision: AgentDecision, _ payload: String, hook: String = "PermissionRequest") -> Data? {
    ClaudeCodeAdapter.output(for: decision, hookEvent: hook, payload: bytes(payload))
}

private struct QuestionParts {
    var text: String
    var options: [String]
    var answerable: Bool
}

private func questionParts(_ event: AgentEvent?) -> QuestionParts? {
    guard case .question(let text, let options, let answerable)? = event?.kind else { return nil }
    return QuestionParts(text: text, options: options, answerable: answerable)
}

// MARK: A permission request

@Test func aPermissionRequestBecomesACardEventWithTheFullCommand() throws {
    let event = try #require(mapped("PermissionRequest", bashPermissionRequest))
    #expect(event.session == AgentSessionInfo(sessionID: fixtureSession, cwd: fixtureCwd, transcriptPath: fixtureTranscript,
                                              agentID: nil, appBundleID: terminalApp))
    guard case .permissionRequest(let tool, let detail, _, _) = event.kind else {
        Issue.record("expected a permission request, got \(event.kind)")
        return
    }
    #expect(tool == "Bash")
    #expect(detail == "touch /tmp/agents-spike/work/x", "the whole command, not the description")
}

@Test func aVeryLongCommandIsCarriedWholeAndTheCardCapsItLater() throws {
    let command = String(repeating: "echo hello && ", count: 1_500) + "true"            // about 21,000 characters
    let payload = #"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_input":{"command":"\#(command)"}}"#
    guard case .permissionRequest(_, let detail, _, _)? = mapped("PermissionRequest", payload)?.kind else {
        Issue.record("expected a permission request")
        return
    }
    #expect(detail == command)
}

@Test func aSubagentRequestCarriesItsAgentIDAndTheTerminalItRunsIn() throws {
    let event = try #require(mapped("PermissionRequest", subagentBashPermissionRequest, app: "com.googlecode.iterm2"))
    #expect(event.session.sessionID == "0427158e-8856-4dca-8ef3-93fbf59ca885", "the parent's session id")
    #expect(event.session.agentID == "a0beb706052f29acd")
    #expect(event.session.appBundleID == "com.googlecode.iterm2")
}

@Test func aSessionWithNoTerminalFoundStillGetsItsEvent() throws {
    let event = try #require(mapped("PermissionRequest", bashPermissionRequest, app: nil))
    #expect(event.session.appBundleID == nil)
}

@Test func aToolThatIsNotBashGetsAOneLineSummaryThenThePrettyPrintedInput() throws {
    guard case .permissionRequest(let tool, let detail, _, _)? = mapped("PermissionRequest", editPermissionRequest)?.kind else {
        Issue.record("expected a permission request")
        return
    }
    #expect(tool == "Edit")
    let lines = detail.split(separator: "\n", omittingEmptySubsequences: false)
    #expect(lines.first == "Edit /tmp/agents-spike/work/main.swift")
    let pretty = lines.dropFirst().joined(separator: "\n")
    #expect(pretty.contains("\n"), "the input is pretty-printed over several lines")
    #expect(pretty.contains(#""new_string" : "let a = 2""#))
    #expect(pretty.contains("/tmp/agents-spike/work/main.swift"), "slashes are not escaped")
    #expect(!pretty.contains(#"\/"#))
}

@Test func aToolWithNoFilePathGetsJustItsNameAsTheSummaryLine() throws {
    let payload = #"{"session_id":"s1","cwd":"/work","tool_name":"WebFetch","tool_input":{"url":"https://example.com/a"}}"#
    guard case .permissionRequest(_, let detail, _, _)? = mapped("PermissionRequest", payload)?.kind else {
        Issue.record("expected a permission request")
        return
    }
    #expect(detail.hasPrefix("WebFetch\n"))
    #expect(detail.contains("https://example.com/a"))
}

@Test func aBashRequestWithoutACommandFallsBackToTheGenericSummary() throws {
    let payload = #"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_input":{"description":"no command here"}}"#
    guard case .permissionRequest(_, let detail, _, _)? = mapped("PermissionRequest", payload)?.kind else {
        Issue.record("expected a permission request")
        return
    }
    #expect(detail.hasPrefix("Bash\n"))
    #expect(detail.contains("no command here"))
}

@Test func permissionRequestHasNoToolUseIDSoTheInputKeyIsTheSortedJsonOfToolInput() throws {
    guard case .permissionRequest(_, _, let toolUseID, let key)? = mapped("PermissionRequest", bashPermissionRequest)?.kind else {
        Issue.record("expected a permission request")
        return
    }
    #expect(toolUseID == nil, "Claude Code 2.1.287 sends no tool_use_id on a PermissionRequest")
    #expect(key == #"{"command":"touch /tmp/agents-spike/work/x","description":"Create file x in the specified directory"}"#)

    // The same input in another key order, with other spacing, is the same key.
    let reordered = #"{"tool_input":{"description":"Create file x in the specified directory","command":"touch /tmp/agents-spike/work/x"},"tool_name":"Bash","cwd":"/w","session_id":"other"}"#
    guard case .permissionRequest(_, _, _, let sameKey)? = mapped("PermissionRequest", reordered)?.kind else {
        Issue.record("expected a permission request")
        return
    }
    #expect(sameKey == key)

    // A different input is a different key.
    let other = bashPermissionRequest.replacingOccurrences(of: "/work/x", with: "/work/y")
    guard case .permissionRequest(_, _, _, let otherKey)? = mapped("PermissionRequest", other)?.kind else {
        Issue.record("expected a permission request")
        return
    }
    #expect(otherKey != key)
}

@Test func theInputKeyOfARequestEqualsTheInputKeyOfItsPostToolUse() throws {
    guard case .permissionRequest(_, _, _, let requestKey)? = mapped("PermissionRequest", bashPermissionRequest)?.kind,
          case .toolFinished(_, _, let finishedKey)? = mapped("PostToolUse", bashPostToolUse)?.kind else {
        Issue.record("expected a request and a finished tool")
        return
    }
    #expect(requestKey == finishedKey, "this equality is how a PostToolUse finds the card whose request has no tool_use_id")
}

@Test func aToolUseIDOnARequestIsKeptWhenAFutureClaudeCodeSendsOne() throws {
    let payload = #"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_use_id":"toolu_abc","tool_input":{"command":"ls"}}"#
    guard case .permissionRequest(_, _, let toolUseID, _)? = mapped("PermissionRequest", payload)?.kind else {
        Issue.record("expected a permission request")
        return
    }
    #expect(toolUseID == "toolu_abc")
}

// MARK: A question

@Test func anAskUserQuestionBecomesAQuestionNeverAPermissionRequest() throws {
    // Arriving as a PermissionRequest, one pick-one question: option buttons.
    let colour = try #require(questionParts(mapped("PermissionRequest", colourQuestionRequest)))
    #expect(colour.text == "Which colour do you prefer?")
    #expect(colour.options == ["Red", "Blue"])
    #expect(colour.answerable)

    // Multi-select: answered in the terminal only.
    let multi = try #require(questionParts(mapped("PermissionRequest", multiSelectQuestionRequest)))
    #expect(multi.options == ["Red", "Blue"])
    #expect(!multi.answerable)

    // Several parts: answered in the terminal only, and the person still sees every part.
    let several = try #require(questionParts(mapped("PermissionRequest", severalPartsQuestionRequest)))
    #expect(several.text == "Which colour?\nWhich size?")
    #expect(several.options == ["Red", "Blue", "Small", "Large"])
    #expect(!several.answerable)

    // Allow and Deny never make an output for a question: they would let the tool run with no answer.
    for payload in [colourQuestionRequest, multiSelectQuestionRequest, severalPartsQuestionRequest] {
        #expect(output(.allow, payload) == nil)
        #expect(output(.deny(message: nil), payload) == nil)
        #expect(output(.deny(message: "no"), payload) == nil)
    }
}

@Test func aQuestionIsAnsweredWithAnAllowThatCarriesTheOriginalInputPlusTheAnswer() throws {
    let result = try #require(output(.answer(label: "Dog"), animalQuestionRequest))
    #expect(parsed(result) == parsed(animalAnswerOutput), "the exact shape the spike confirmed Claude Code accepts")
    #expect(!result.contains(UInt8(ascii: "\n")), "a single line")

    // The other option answers with its own label, and the question text is the key.
    let cat = try #require(parsed(output(.answer(label: "Cat"), animalQuestionRequest)))
    let decision = try #require(((cat["hookSpecificOutput"] as? NSDictionary)?["decision"]) as? NSDictionary)
    let updated = try #require(decision["updatedInput"] as? NSDictionary)
    #expect(updated["answers"] as? NSDictionary == ["Which animal do you prefer?": "Cat"])
    #expect(decision["behavior"] as? String == "allow")
}

@Test func anAnswerThatIsNotOneOfTheOptionsOrForAQuestionThatCannotBeAnsweredGivesNil() throws {
    #expect(output(.answer(label: "Green"), colourQuestionRequest) == nil, "not one of the options")
    #expect(output(.answer(label: "red"), colourQuestionRequest) == nil, "the label must match exactly")
    #expect(output(.answer(label: ""), colourQuestionRequest) == nil)
    #expect(output(.answer(label: "Red"), multiSelectQuestionRequest) == nil, "multi-select is not answered from Island")
    #expect(output(.answer(label: "Red"), severalPartsQuestionRequest) == nil, "several parts are not answered from Island")
    #expect(output(.answer(label: "Red"), bashPermissionRequest) == nil, "only a question takes an answer")
    #expect(output(.answer(label: "Red"), colourQuestionRequest, hook: "PostToolUse") == nil)
}

@Test func aQuestionWithNoReadableQuestionIsStillAQuestionAndCannotBeAnswered() throws {
    let noInput = #"{"session_id":"s1","cwd":"/work","tool_name":"AskUserQuestion"}"#
    let empty = #"{"session_id":"s1","cwd":"/work","tool_name":"AskUserQuestion","tool_input":{"questions":[]}}"#
    let noOptions = #"{"session_id":"s1","cwd":"/work","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Why?","multiSelect":false}]}}"#
    for payload in [noInput, empty, noOptions] {
        let parts = try #require(questionParts(mapped("PermissionRequest", payload)), "still a question card, never a permission request")
        #expect(parts.options.isEmpty)
        #expect(!parts.answerable)
        #expect(output(.allow, payload) == nil)
        #expect(output(.answer(label: "x"), payload) == nil)
    }
    #expect(questionParts(mapped("PermissionRequest", noOptions))?.text == "Why?")
}

// MARK: The other events

@Test func stopPromptSubmitSessionEndPostToolUseAndPostToolUseFailureMapToTheirKinds() throws {
    #expect(try #require(mapped("Stop", stopFinished)).kind == .stopped(backgroundTasksRunning: false))
    #expect(try #require(mapped("UserPromptSubmit", userPromptSubmit)).kind == .promptSubmitted)
    #expect(try #require(mapped("SessionEnd", sessionEnd)).kind == .sessionEnded)

    let finished = try #require(mapped("PostToolUse", bashPostToolUse))
    #expect(finished.kind == .toolFinished(toolUseID: "toolu_016ELD1AMY46ZoqzVMswzpzZ", tool: "Bash",
                                           inputKey: #"{"command":"touch /tmp/agents-spike/work/x","description":"Create file x in the specified directory"}"#))
    #expect(finished.session.sessionID == fixtureSession)
    #expect(finished.session.appBundleID == terminalApp)

    let failed = try #require(mapped("PostToolUseFailure", bashPostToolUseFailure))
    #expect(failed.kind == .toolFinished(toolUseID: "toolu_01CBJwd13RpvmG88nLkCKFNW", tool: "Bash",
                                         inputKey: #"{"command":"ls /nonexistent-spike-dir","description":"Check if the directory exists"}"#),
            "a failing tool clears a card exactly as a succeeding one does")
    #expect(failed.session.sessionID == "10afa5ba-37fa-4c03-8d57-4fc7d5a7aec0")
}

@Test func aToolFinishedWithoutAnInputOrAnIDStillClearsWhatItCan() throws {
    let bare = #"{"session_id":"s1","cwd":"/work"}"#
    #expect(try #require(mapped("PostToolUse", bare)).kind == .toolFinished(toolUseID: nil, tool: nil, inputKey: nil))
    let toolOnly = #"{"session_id":"s1","cwd":"/work","tool_name":"Read"}"#
    #expect(try #require(mapped("PostToolUseFailure", toolOnly)).kind == .toolFinished(toolUseID: nil, tool: "Read", inputKey: nil))
}

@Test func aStopWithBackgroundTasksIsMarkedAsSuch() throws {
    #expect(try #require(mapped("Stop", stopWithBackgroundTasks)).kind == .stopped(backgroundTasksRunning: true))
    #expect(try #require(mapped("Stop", stopFinished)).kind == .stopped(backgroundTasksRunning: false))
    // A Stop from a Claude Code with no background_tasks field at all is a plain stop.
    #expect(try #require(mapped("Stop", #"{"session_id":"s1","cwd":"/work"}"#)).kind == .stopped(backgroundTasksRunning: false))
    #expect(try #require(mapped("Stop", #"{"session_id":"s1","cwd":"/work","background_tasks":null}"#)).kind == .stopped(backgroundTasksRunning: false))
}

@Test func everyNotificationGivesNil() {
    // It carries no question text, and the PermissionRequest already made the card.
    #expect(mapped("Notification", permissionPromptNotification) == nil)
    #expect(mapped("Notification", idlePromptNotification) == nil)
    #expect(mapped("Notification", #"{"session_id":"s1","cwd":"/work","notification_type":"agent_needs_input","message":"?"}"#) == nil)
    #expect(mapped("Notification", #"{"session_id":"s1","cwd":"/work"}"#) == nil)
}

@Test func anUnattendedRunGivesNilForEveryEvent() {
    for fixture in attendedFixtures {
        #expect(mapped(fixture.hook, fixture.payload, attended: true) != nil, "\(fixture.hook) maps when attended")
        #expect(mapped(fixture.hook, fixture.payload, attended: false) == nil, "\(fixture.hook) of a `claude -p` run is ignored")
    }
    #expect(output(.allow, bashPermissionRequest) != nil, "an answer needs no attended flag: it only exists for an event that was made")
}

// MARK: Never a crash, never an answer

@Test func anUnknownEventMissingFieldsGarbageAndA5MBPayloadGiveNilAndNeverCrash() {
    // An event this version does not know, or one it deliberately ignores.
    for hook in ["SubagentStop", "SubagentStart", "PreToolUse", "PermissionDenied", "StopFailure", "SomethingNewFromClaude", "", "permissionrequest"] {
        #expect(mapped(hook, bashPermissionRequest) == nil, "\(hook) is not mapped")
    }

    // Missing or wrongly typed fields: no session, no tool name, no tool input to show.
    let broken = [
        #"{"cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls"}}"#,
        #"{"session_id":"","cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls"}}"#,
        #"{"session_id":7,"cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls"}}"#,
        #"{"session_id":"s1","cwd":"/work","tool_input":{"command":"ls"}}"#,
        #"{"session_id":"s1","cwd":"/work","tool_name":"","tool_input":{"command":"ls"}}"#,
        #"{"session_id":"s1","cwd":"/work","tool_name":["Bash"],"tool_input":{"command":"ls"}}"#,
        #"{"session_id":"s1","cwd":"/work","tool_name":"Bash"}"#,
        #"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_input":"ls"}"#,
        #"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_input":null}"#,
        #"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls","n":1e999}}"#,
    ]
    for payload in broken {
        #expect(mapped("PermissionRequest", payload) == nil, "\(payload) must not make a card")
        #expect(output(.allow, payload) == nil, "and must not be answered: \(payload)")
    }
    for hook in ["Stop", "UserPromptSubmit", "SessionEnd", "PostToolUse", "PostToolUseFailure"] {
        #expect(mapped(hook, #"{"cwd":"/work"}"#) == nil, "\(hook) with no session id")
    }

    // Not JSON at all, or JSON that is not an object.
    let garbage: [Data] = [
        Data(), Data("null".utf8), Data("[]".utf8), Data("[1,2,3]".utf8), Data("\"text\"".utf8), Data("42".utf8), Data("{".utf8),
        Data("{\"session_id\":".utf8), Data("not json".utf8), Data([0xFF, 0xFE, 0x00, 0x7B, 0x80]),
        Data(String(repeating: "[", count: 200_000).utf8), Data(String(repeating: "{\"a\":", count: 50_000).utf8),
    ]
    for payload in garbage {
        for hook in ["PermissionRequest", "PostToolUse", "PostToolUseFailure", "Stop", "UserPromptSubmit", "SessionEnd", "Notification"] {
            #expect(ClaudeCodeAdapter.event(hookEvent: hook, payload: payload, terminalBundleID: nil, attended: true) == nil)
        }
        #expect(ClaudeCodeAdapter.output(for: .allow, hookEvent: "PermissionRequest", payload: payload) == nil)
        #expect(ClaudeCodeAdapter.output(for: .deny(message: "x"), hookEvent: "PermissionRequest", payload: payload) == nil)
        #expect(ClaudeCodeAdapter.output(for: .answer(label: "Red"), hookEvent: "PermissionRequest", payload: payload) == nil)
    }

    // A message of several megabytes: a valid request with a 5 MB command, and 5 MB of garbage bytes.
    let hugeValid = bytes(#"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_input":{"command":""# + String(repeating: "a", count: 5_000_000) + #""}}"#)
    let hugeGarbage = Data(repeating: 0x61, count: 5_000_000)
    for hook in ["PermissionRequest", "PostToolUse", "Stop", "SessionEnd"] {
        #expect(ClaudeCodeAdapter.event(hookEvent: hook, payload: hugeValid, terminalBundleID: terminalApp, attended: true) == nil)
        #expect(ClaudeCodeAdapter.event(hookEvent: hook, payload: hugeGarbage, terminalBundleID: terminalApp, attended: true) == nil)
    }
    #expect(ClaudeCodeAdapter.output(for: .allow, hookEvent: "PermissionRequest", payload: hugeValid) == nil)
    #expect(ClaudeCodeAdapter.output(for: .answer(label: "Red"), hookEvent: "PermissionRequest", payload: hugeValid) == nil)
}

/// A request whose tool_input is `levels` objects inside each other, so the whole payload is `levels + 1` deep.
private func nestedRequest(levels: Int) -> String {
    #"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_input":"# + String(repeating: #"{"a":"#, count: levels) + "1" + String(repeating: "}", count: levels) + "}"
}

@Test func aPayloadNestedTooDeeplyForTheParserIsIgnoredAndOneWithinTheLimitIsNot() throws {
    // The JSON parser recurses per level; a few hundred levels of objects overflow a worker thread's stack and kill the
    // process (found by the first version of the garbage test above). Such a payload is refused before the parser sees it.
    let limit = AgentWire.maxNesting
    #expect(mapped("PermissionRequest", nestedRequest(levels: limit - 1)) != nil, "a payload exactly at the limit still works")
    #expect(mapped("PermissionRequest", nestedRequest(levels: limit)) == nil, "one level more is refused")
    for levels in [500, 511, 600, 10_000, 100_000] {
        #expect(mapped("PermissionRequest", nestedRequest(levels: levels)) == nil)
        #expect(mapped("PostToolUse", nestedRequest(levels: levels)) == nil)
        #expect(output(.allow, nestedRequest(levels: levels)) == nil)
    }

    // Brackets inside a string, escaped quotes included, are text and do not count as nesting.
    let brackets = String(repeating: "[{", count: 400)
    let inAString = #"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_input":{"command":"echo \"\#(brackets)\" \\\\","note":"\#(brackets)"}}"#
    #expect(mapped("PermissionRequest", inAString) != nil)
}

/// Every way Foundation's JSON parsers will also read text that is not UTF-8.
private let nonUTF8Encodings: [String.Encoding] = [.utf16, .utf16LittleEndian, .utf16BigEndian, .utf32, .utf32LittleEndian, .utf32BigEndian]

@Test func aPayloadInUtf16OrUtf32IsIgnoredAtEveryEntryPoint() throws {
    // Claude Code writes UTF-8. The parsers would read UTF-16 and UTF-32 too, which slips past a guard that looks at UTF-8 bytes,
    // so anything holding a NUL byte (every UTF-16 or UTF-32 document does; UTF-8 JSON never does) is refused.
    for encoding in nonUTF8Encodings {
        for fixture in attendedFixtures {
            let payload = try #require(fixture.payload.data(using: encoding))
            #expect(ClaudeCodeAdapter.event(hookEvent: fixture.hook, payload: payload, terminalBundleID: terminalApp, attended: true) == nil,
                    "\(fixture.hook) in \(encoding) must not make an event")
            #expect(ClaudeCodeAdapter.output(for: .allow, hookEvent: fixture.hook, payload: payload) == nil)
            #expect(ClaudeCodeAdapter.output(for: .deny(message: "x"), hookEvent: fixture.hook, payload: payload) == nil)
        }
        let animal = try #require(animalQuestionRequest.data(using: encoding))
        #expect(ClaudeCodeAdapter.output(for: .answer(label: "Dog"), hookEvent: "PermissionRequest", payload: animal) == nil)
        let shortRequest = try #require(#"{"decision":"allow"}"#.data(using: encoding))
        #expect(ClaudeCodeAdapter.event(hookEvent: "PermissionRequest", payload: shortRequest, terminalBundleID: nil, attended: true) == nil)
        #expect(ClaudeCodeAdapter.output(for: .allow, hookEvent: "PermissionRequest", payload: shortRequest) == nil)
    }
    // A NUL byte anywhere is enough, even in an otherwise good UTF-8 request.
    var withNul = bytes(bashPermissionRequest)
    withNul.insert(0x00, at: withNul.count / 2)
    #expect(ClaudeCodeAdapter.event(hookEvent: "PermissionRequest", payload: withNul, terminalBundleID: nil, attended: true) == nil)
    #expect(ClaudeCodeAdapter.output(for: .allow, hookEvent: "PermissionRequest", payload: withNul) == nil)
}

@Test func aDeeplyNestedUtf16PayloadWithOneStrayQuoteLookalikeIsIgnoredAndNeverCrashes() throws {
    // U+2200 is the bytes 00 22 in UTF-16LE: a guard that reads those bytes as UTF-8 sees a `"`, loses track of which brackets
    // are inside a string and counts none of them, while the parser reads the document as UTF-16 and recurses 5,000 levels.
    let nested = #"{"session_id":"s1","note":"\#u{2200}","cwd":"/work","tool_name":"Bash","tool_input":"#
        + String(repeating: #"{"a":"#, count: 5_000) + "1" + String(repeating: "}", count: 5_000) + "}"
    for encoding in nonUTF8Encodings {
        let payload = try #require(nested.data(using: encoding))
        for hook in ["PermissionRequest", "PostToolUse", "PostToolUseFailure", "Stop", "UserPromptSubmit", "SessionEnd"] {
            #expect(ClaudeCodeAdapter.event(hookEvent: hook, payload: payload, terminalBundleID: nil, attended: true) == nil)
        }
        #expect(ClaudeCodeAdapter.output(for: .allow, hookEvent: "PermissionRequest", payload: payload) == nil)
    }
}

@Test func extraAndUnknownFieldsAreIgnored() throws {
    let payload = #"{"session_id":"s1","cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls","timeout":5000,"flag":true,"nested":{"a":[1,2,null]}},"brand_new":{"x":1},"permission_suggestions":"surprise"}"#
    guard case .permissionRequest(let tool, let detail, _, let key)? = mapped("PermissionRequest", payload)?.kind else {
        Issue.record("expected a permission request")
        return
    }
    #expect(tool == "Bash" && detail == "ls")
    #expect(key == #"{"command":"ls","flag":true,"nested":{"a":[1,2,null]},"timeout":5000}"#)
}

// MARK: What goes back to Claude Code

@Test func allowDenyAndAnswerEncodeToClaudesExactJson() throws {
    // The shapes the spike confirmed (items 4 and 5), for an ordinary tool.
    let allow = parsed(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#)
    #expect(parsed(output(.allow, bashPermissionRequest)) == allow)

    let deny = parsed(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"x"}}}"#)
    #expect(parsed(output(.deny(message: "x"), bashPermissionRequest)) == deny)

    // No message: the key is left out, not null.
    let denyQuietly = parsed(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny"}}}"#)
    #expect(parsed(output(.deny(message: nil), bashPermissionRequest)) == denyQuietly)
    #expect(parsed(output(.deny(message: ""), bashPermissionRequest)) == denyQuietly)

    // Quotes, newlines, slashes and non-Latin text survive as JSON.
    let message = "No: \"rm -rf /\"\nline two \u{2028} caf\u{00E9} \u{05E9}\u{05DC}\u{05D5}\u{05DD}"
    let escaped = try #require(output(.deny(message: message), bashPermissionRequest))
    #expect(!escaped.contains(UInt8(ascii: "\n")), "one line, the newline is escaped")
    let decision = try #require(((parsed(escaped)?["hookSpecificOutput"] as? NSDictionary)?["decision"]) as? NSDictionary)
    #expect(decision["message"] as? String == message)

    // Nothing to say gives no output at all (the helper then exits with no decision).
    #expect(output(.noDecision, bashPermissionRequest) == nil)
    #expect(output(.noDecision, colourQuestionRequest) == nil)

    // The same output on every call: sorted keys, no spaces, no trailing newline.
    let first = try #require(output(.allow, bashPermissionRequest))
    #expect(first == output(.allow, bashPermissionRequest))
    #expect(String(data: first, encoding: .utf8) == #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#)
}

@Test func onlyAPermissionRequestHookTakesADecision() {
    for hook in ["PostToolUse", "PostToolUseFailure", "Stop", "UserPromptSubmit", "SessionEnd", "Notification", "PreToolUse", ""] {
        #expect(output(.allow, bashPermissionRequest, hook: hook) == nil, "\(hook) has no decision to give")
        #expect(output(.deny(message: "x"), bashPermissionRequest, hook: hook) == nil)
    }
}
