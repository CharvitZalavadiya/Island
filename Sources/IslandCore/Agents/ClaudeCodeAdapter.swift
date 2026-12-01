import Foundation

/// Claude Code's hooks, in both directions: what a hook payload means to Island, and the exact JSON that answers one.
///
/// It reads only what it needs, with `JSONSerialization`, and is tolerant of extra fields and of missing optional ones.
/// What it cannot make sense of gives `nil`: that is never a crash and never an answer, so the agent falls back to its own
/// terminal prompt. The field names are those of Claude Code 2.1.287 as the spike saw them
/// (docs/superpowers/specs/2026-11-19-agents-spike-results.md), not as the docs summarise them.
public enum ClaudeCodeAdapter {
    private static let requestHook = "PermissionRequest"
    private static let questionTool = "AskUserQuestion"

    // MARK: Payload to event

    /// The event a hook payload stands for, or nil when it stands for none: an event Island does not use (every
    /// `Notification`: it carries no question text), a run nobody sits at (`claude -p`), or a payload it cannot read.
    public static func event(hookEvent: String, payload: Data, terminalBundleID: String?, attended: Bool) -> AgentEvent? {
        guard attended else { return nil }
        switch hookEvent {
        case requestHook, "PostToolUse", "PostToolUseFailure", "Stop", "UserPromptSubmit", "SessionEnd": break
        default: return nil
        }
        guard let root = object(from: payload), let sessionID = text(root["session_id"]) else { return nil }
        let session = AgentSessionInfo(
            sessionID: sessionID,
            cwd: root["cwd"] as? String ?? "",
            transcriptPath: text(root["transcript_path"]),
            agentID: text(root["agent_id"]),
            appBundleID: terminalBundleID
        )

        let kind: AgentEventKind?
        switch hookEvent {
        case requestHook:
            kind = requestKind(root)
        case "PostToolUse", "PostToolUseFailure":
            // A failing tool clears its card exactly as a succeeding one does; `PostToolUseFailure` is the one that fires
            // when a command exits non-zero after a Yes in the terminal.
            kind = .toolFinished(toolUseID: text(root["tool_use_id"]), tool: text(root["tool_name"]),
                                 inputKey: (root["tool_input"] as? [String: Any]).flatMap { canonicalJSON($0) })
        case "Stop":
            // Stop also fires while a background agent still runs; the turn is then only paused.
            kind = .stopped(backgroundTasksRunning: !((root["background_tasks"] as? [Any])?.isEmpty ?? true))
        case "UserPromptSubmit":
            kind = .promptSubmitted
        case "SessionEnd":
            kind = .sessionEnded
        default:
            kind = nil
        }
        return kind.map { AgentEvent(session: session, kind: $0) }
    }

    private static func requestKind(_ root: [String: Any]) -> AgentEventKind? {
        guard let tool = text(root["tool_name"]) else { return nil }
        let input = root["tool_input"] as? [String: Any]

        // A question is never a permission request, whatever it looks like: Allow would let the tool run with no answer.
        if tool == questionTool {
            let parts = questions(in: input)
            return .question(text: parts.parts.map(\.text).joined(separator: "\n"),
                             options: parts.parts.flatMap(\.options),
                             answerable: parts.answerableText != nil)
        }

        guard let input, let inputKey = canonicalJSON(input) else { return nil }
        return .permissionRequest(tool: tool, detail: detail(tool: tool, input: input), toolUseID: text(root["tool_use_id"]), inputKey: inputKey)
    }

    /// What the person approves: the whole command for Bash; for any other tool a one-line summary, then the whole input.
    private static func detail(tool: String, input: [String: Any]) -> String {
        if tool == "Bash", let command = input["command"] as? String, !command.isEmpty { return command }
        var summary = tool
        if let path = text(input["file_path"]) { summary += " " + path }
        guard let pretty = canonicalJSON(input, pretty: true) else { return summary }
        return summary + "\n" + pretty
    }

    // MARK: Decision to hook output

    /// The JSON Claude Code reads from the hook's stdout, or nil when there is nothing to say (the hook then exits with no
    /// decision and the terminal prompt shows). It is one line, keys sorted, with no trailing newline.
    ///
    /// `payload` is the request's own: the tool says whether Allow and Deny make sense (never for a question), and an answer
    /// is the original `tool_input` plus `answers`, the shape the spike confirmed Claude Code accepts.
    public static func output(for decision: AgentDecision, hookEvent: String, payload: Data) -> Data? {
        // Only a request `event` would have made a card for gets an output: a payload that is cut short or garbled never does.
        guard hookEvent == requestHook, decision != .noDecision,
              let root = object(from: payload), text(root["session_id"]) != nil, requestKind(root) != nil,
              let tool = text(root["tool_name"]) else { return nil }
        let isQuestion = tool == questionTool

        switch decision {
        case .allow:
            return isQuestion ? nil : hookOutput(["behavior": "allow"])
        case .deny(let message):
            guard !isQuestion else { return nil }
            var verdict: [String: Any] = ["behavior": "deny"]
            if let message, !message.isEmpty { verdict["message"] = message }
            return hookOutput(verdict)
        case .answer(let label):
            // Only the case the spike tried: one question, pick one. The answer must be one of its options, word for word.
            guard isQuestion, let input = root["tool_input"] as? [String: Any] else { return nil }
            let asked = questions(in: input)
            guard let question = asked.answerableText, asked.parts[0].options.contains(label) else { return nil }
            var updated = input
            updated["answers"] = [question: label]
            return hookOutput(["behavior": "allow", "updatedInput": updated])
        case .noDecision:
            return nil
        }
    }

    private static func hookOutput(_ decision: [String: Any]) -> Data? {
        let result: [String: Any] = ["hookSpecificOutput": ["hookEventName": requestHook, "decision": decision]]
        guard JSONSerialization.isValidJSONObject(result) else { return nil }
        return try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: The parts of an AskUserQuestion

    private struct Question {
        var text: String
        var options: [String]
        var multiSelect: Bool
    }

    private struct Questions {
        var parts: [Question]
        /// How many entries `questions` has, readable or not.
        var count: Int

        /// The question text, when this is the one case Island answers: exactly one question, pick one, with options.
        var answerableText: String? {
            guard count == 1, parts.count == 1, let only = parts.first, !only.multiSelect, !only.options.isEmpty, !only.text.isEmpty else { return nil }
            return only.text
        }
    }

    private static func questions(in input: [String: Any]?) -> Questions {
        guard let entries = input?["questions"] as? [Any] else { return Questions(parts: [], count: 0) }
        let parts = entries.compactMap { entry -> Question? in
            guard let entry = entry as? [String: Any] else { return nil }
            let options = (entry["options"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap { text($0["label"]) } }
            // No multiSelect means pick one (its default); anything but a plain false is treated as multi-select, to be safe.
            let multiSelect = entry["multiSelect"].map { $0 is NSNull ? false : ($0 as? Bool ?? true) } ?? false
            return Question(text: entry["question"] as? String ?? "", options: options, multiSelect: multiSelect)
        }
        return Questions(parts: parts, count: entries.count)
    }

    // MARK: JSON helpers

    /// The payload as an object, or nil when it is too long, nested too deeply for the parser to be safe, not JSON, or not an object.
    private static func object(from payload: Data) -> [String: Any]? {
        guard payload.count <= AgentLimits.maxMessageBytes, !AgentWire.isNestedTooDeeply(payload) else { return nil }
        return (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
    }

    /// A string that is there and not empty.
    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        return value
    }

    /// The same object always gives the same text: keys sorted, no spaces, slashes not escaped. nil for an object JSON cannot
    /// carry (a number that overflowed to infinity), which is checked first because writing it would raise an exception.
    private static func canonicalJSON(_ object: [String: Any], pretty: Bool = false) -> String? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        return (try? JSONSerialization.data(withJSONObject: object, options: options)).flatMap { String(data: $0, encoding: .utf8) }
    }
}
