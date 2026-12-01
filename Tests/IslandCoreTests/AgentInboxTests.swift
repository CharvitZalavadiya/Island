import Foundation
import Testing
@testable import IslandCore

// The inbox: what is waiting on the person, what clears it, and which finished turns are worth announcing.
// Time is always passed in, so every case here is exact.

// MARK: Helpers

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let terminalApp = "com.apple.Terminal"
private let browserApp = "com.apple.Safari"
private let bashLs = #"{"command":"ls"}"#
private let bashPwd = #"{"command":"pwd"}"#

private func session(_ id: String = "s1", agent: String? = nil, app: String? = terminalApp) -> AgentSessionInfo {
    AgentSessionInfo(sessionID: id, cwd: "/work/\(id)", transcriptPath: nil, agentID: agent, appBundleID: app)
}

private func permission(_ who: AgentSessionInfo = session(), tool: String = "Bash", detail: String = "ls", toolUseID: String? = nil, inputKey: String = bashLs) -> AgentEvent {
    AgentEvent(session: who, kind: .permissionRequest(tool: tool, detail: detail, toolUseID: toolUseID, inputKey: inputKey))
}

private func question(_ who: AgentSessionInfo = session(), text: String = "Which one?", options: [String] = ["A", "B"], answerable: Bool = true) -> AgentEvent {
    AgentEvent(session: who, kind: .question(text: text, options: options, answerable: answerable))
}

private func toolFinished(_ who: AgentSessionInfo = session(), toolUseID: String? = nil, tool: String? = "Bash", inputKey: String? = bashLs) -> AgentEvent {
    AgentEvent(session: who, kind: .toolFinished(toolUseID: toolUseID, tool: tool, inputKey: inputKey))
}

private func prompt(_ who: AgentSessionInfo = session()) -> AgentEvent { AgentEvent(session: who, kind: .promptSubmitted) }
private func stop(_ who: AgentSessionInfo = session(), background: Bool = false) -> AgentEvent {
    AgentEvent(session: who, kind: .stopped(backgroundTasksRunning: background))
}
private func sessionEnd(_ who: AgentSessionInfo = session()) -> AgentEvent { AgentEvent(session: who, kind: .sessionEnded) }

extension AgentInbox {
    /// Applies an event the way the controller would, with defaults for what a case does not care about.
    fileprivate mutating func feed(_ event: AgentEvent, connection: AgentConnectionID? = nil, frontmost: String? = nil, label: String = "work", at now: Date = t0) -> AgentInboxResult {
        apply(event, label: label, connection: connection, frontmostBundleID: frontmost, at: now)
    }
}

/// A card for `event` that is waiting on `connection`.
private func waiting(_ inbox: inout AgentInbox, _ event: AgentEvent, connection: AgentConnectionID, at now: Date = t0) throws -> AgentCard {
    try #require(inbox.feed(event, connection: connection, at: now).added)
}

// MARK: Waiting

@Test func aPermissionRequestWaitsUntilItsConnectionCloses() throws {
    var inbox = AgentInbox()
    let result = inbox.feed(permission(toolUseID: "u1", inputKey: bashLs), connection: 7, label: "Fix login", at: t0)

    let card = try #require(result.added)
    #expect(card.kind == .permission)
    #expect(card.session == session())
    #expect(card.label == "Fix login")
    #expect(card.detail == "ls")
    #expect(card.title.contains("Bash"))
    #expect(card.toolUseID == "u1")
    #expect(card.inputKey == bashLs)
    #expect(card.connection == 7)
    #expect(card.createdAt == t0)
    #expect(!card.id.isEmpty)
    #expect(result.cleared.isEmpty && result.announceFinished == nil)
    #expect(inbox.pending == [card])

    // Nothing but its own connection ending takes it away.
    #expect(inbox.connectionClosed(8).isEmpty)
    #expect(inbox.pending == [card])
    #expect(inbox.connectionClosed(7) == [card])
    #expect(inbox.pending.isEmpty)
    #expect(inbox.connectionClosed(7).isEmpty, "a second close finds nothing")
}

@Test func twoRequestsFromOneSessionAreTwoCardsAndClearingOneLeavesTheOther() throws {
    var inbox = AgentInbox()
    let first = try waiting(&inbox, permission(tool: "Bash", detail: "ls", toolUseID: "u1", inputKey: bashLs), connection: 1)
    let second = try waiting(&inbox, permission(tool: "Edit", detail: "Edit a.txt", toolUseID: "u2", inputKey: #"{"file_path":"a.txt"}"#), connection: 2, at: t0.addingTimeInterval(1))

    #expect(first.id != second.id)
    #expect(first.session.sessionID == second.session.sessionID)
    #expect(inbox.pending == [first, second], "oldest first")

    // Route 1: the connection of one closes.
    var byConnection = inbox
    #expect(byConnection.connectionClosed(1) == [first])
    #expect(byConnection.pending == [second])

    // Route 2: the tool of one finishes.
    var byTool = inbox
    let finished = byTool.feed(toolFinished(toolUseID: "u2", tool: "Edit", inputKey: #"{"file_path":"a.txt"}"#))
    #expect(finished.cleared == [second])
    #expect(byTool.pending == [first])

    // Route 3: one is taken off by hand.
    var byHand = inbox
    #expect(byHand.remove(cardID: second.id) == second)
    #expect(byHand.pending == [first])
}

@Test func everyCardGetsItsOwnID() throws {
    var inbox = AgentInbox()
    var ids: Set<String> = []
    for number in 0..<50 {
        // The same session and the same connection number each time: only the inbox keeps the ids apart.
        ids.insert(try waiting(&inbox, permission(inputKey: "{\"n\":\(number)}"), connection: 3).id)
    }
    #expect(ids.count == 50)
    #expect(inbox.pending.count == 50)
}

@Test func aRequestNobodyWaitsOnMakesNoCard() {
    var inbox = AgentInbox()
    let a = inbox.feed(permission(), connection: nil)
    let b = inbox.feed(question(), connection: nil)
    #expect(a == AgentInboxResult() && b == AgentInboxResult())
    #expect(inbox.pending.isEmpty && inbox.recent.isEmpty)
}

// MARK: Clearing by a finished tool

@Test func aPostToolUseOrPostToolUseFailureClearsTheOldestCardMatchingByToolUseIDWhenBothHaveOneElseByToolNameAndInputKey() throws {
    // PostToolUse and PostToolUseFailure both reach the inbox as `.toolFinished`; the adapter test below feeds the failure in.

    // Both have an id: the id decides, even over an older card with the same tool and input.
    var byID = AgentInbox()
    let older = try waiting(&byID, permission(toolUseID: "u1", inputKey: bashLs), connection: 1)
    let newer = try waiting(&byID, permission(toolUseID: "u2", inputKey: bashLs), connection: 2, at: t0.addingTimeInterval(1))
    #expect(byID.feed(toolFinished(toolUseID: "u2", tool: "Bash", inputKey: bashLs)).cleared == [newer])
    #expect(byID.pending == [older])

    // Two different ids are two different calls, whatever their tool and input say.
    #expect(byID.feed(toolFinished(toolUseID: "other", tool: "Bash", inputKey: bashLs)).cleared.isEmpty)
    #expect(byID.pending == [older])

    // A card with no id (a real PermissionRequest has none) matches by tool and input.
    var byInput = AgentInbox()
    let plain = try waiting(&byInput, permission(tool: "Bash", toolUseID: nil, inputKey: bashLs), connection: 1)
    let result = byInput.feed(toolFinished(toolUseID: "u9", tool: "Bash", inputKey: bashLs))
    #expect(result.cleared == [plain], "only one side has an id, so tool and input decide")
    #expect(result.added == nil && result.announceFinished == nil)
    #expect(byInput.pending.isEmpty)

    // The other way round: the card has an id and the finished tool does not.
    var cardHasID = AgentInbox()
    let withID = try waiting(&cardHasID, permission(tool: "Bash", toolUseID: "u1", inputKey: bashLs), connection: 1)
    #expect(cardHasID.feed(toolFinished(toolUseID: nil, tool: "Bash", inputKey: bashLs)).cleared == [withID])
}

@Test func aPostToolUseForAnotherToolOrInputClearsNothing() throws {
    var inbox = AgentInbox()
    let card = try waiting(&inbox, permission(tool: "Bash", toolUseID: nil, inputKey: bashLs), connection: 1)

    let others: [AgentEvent] = [
        toolFinished(tool: "Edit", inputKey: bashLs),                       // another tool, the same input
        toolFinished(tool: "Bash", inputKey: bashPwd),                      // the same tool, another input
        toolFinished(tool: "Bash", inputKey: nil),                          // no input to compare
        toolFinished(tool: nil, inputKey: bashLs),                          // no tool to compare
        toolFinished(tool: nil, inputKey: nil),
        toolFinished(toolUseID: "u1", tool: "Edit", inputKey: bashPwd),     // an id alone, and the card has none
    ]
    for other in others {
        #expect(inbox.feed(other).cleared.isEmpty)
        #expect(inbox.pending == [card])
    }
    // A finished Bash does not clear a question either.
    let asked = try waiting(&inbox, question(), connection: 2)
    #expect(inbox.feed(toolFinished(tool: "Bash", inputKey: bashLs)).cleared == [card], "the permission card, never the question")
    #expect(inbox.pending == [asked])
}

@Test func twoIdenticalRequestsAreClearedOneAtATimeOldestFirst() throws {
    var inbox = AgentInbox()
    let first = try waiting(&inbox, permission(inputKey: bashLs), connection: 1)
    let second = try waiting(&inbox, permission(inputKey: bashLs), connection: 2, at: t0.addingTimeInterval(1))
    #expect(first.id != second.id)

    #expect(inbox.feed(toolFinished()).cleared == [first])
    #expect(inbox.pending == [second])
    #expect(inbox.feed(toolFinished()).cleared == [second])
    #expect(inbox.pending.isEmpty)
    #expect(inbox.feed(toolFinished()).cleared.isEmpty, "nothing left to clear")
}

@Test func aFailedCommandAfterATerminalYesClearsItsCardThroughTheAdapter() throws {
    // Real shapes: the request has no tool_use_id, the failure hook has one, and both carry the same tool_input.
    let request = #"{"session_id":"s1","cwd":"/work/s1","tool_name":"Bash","tool_input":{"command":"false","description":"fails"}}"#
    let failure = #"{"session_id":"s1","cwd":"/work/s1","tool_name":"Bash","tool_use_id":"toolu_01","tool_input":{"description":"fails","command":"false"},"error":"exit 1"}"#
    let asked = try #require(ClaudeCodeAdapter.event(hookEvent: "PermissionRequest", payload: Data(request.utf8), terminalBundleID: terminalApp, attended: true))
    let failed = try #require(ClaudeCodeAdapter.event(hookEvent: "PostToolUseFailure", payload: Data(failure.utf8), terminalBundleID: terminalApp, attended: true))

    var inbox = AgentInbox()
    let card = try #require(inbox.feed(asked, connection: 4).added)
    #expect(inbox.feed(failed).cleared == [card])
    #expect(inbox.pending.isEmpty)
}

// MARK: Clearing by the turn

@Test func stopAndPromptSubmitClearTheMainAgentsCardsOfThatSessionOnly() throws {
    func fresh() throws -> (AgentInbox, main: AgentCard, subagent: AgentCard, other: AgentCard) {
        var inbox = AgentInbox()
        let main = try waiting(&inbox, permission(session("s1"), inputKey: bashLs), connection: 1)
        let subagent = try waiting(&inbox, permission(session("s1", agent: "sub-1"), inputKey: bashPwd), connection: 2)
        let other = try waiting(&inbox, permission(session("s2"), inputKey: bashLs), connection: 3)
        return (inbox, main, subagent, other)
    }

    var onPrompt = try fresh()
    let promptResult = onPrompt.0.feed(prompt(session("s1")))
    #expect(promptResult.cleared == [onPrompt.main])
    #expect(onPrompt.0.pending == [onPrompt.subagent, onPrompt.other], "the subagent's card and the other session's survive")

    var onStop = try fresh()
    let stopResult = onStop.0.feed(stop(session("s1")))
    #expect(stopResult.cleared == [onStop.main])
    #expect(onStop.0.pending == [onStop.subagent, onStop.other])

    // A question card goes with the main agent's turn like any card.
    var withQuestion = try fresh()
    let asked = try waiting(&withQuestion.0, question(session("s1")), connection: 4)
    #expect(withQuestion.0.feed(stop(session("s1"))).cleared == [withQuestion.main, asked])
}

@Test func aStopWhileBackgroundTasksRunStillClearsTheMainAgentsCards() throws {
    var inbox = AgentInbox()
    let main = try waiting(&inbox, permission(session("s1")), connection: 1)
    let subagent = try waiting(&inbox, permission(session("s1", agent: "sub-1"), inputKey: bashPwd), connection: 2)
    #expect(inbox.feed(stop(session("s1"), background: true)).cleared == [main])
    #expect(inbox.pending == [subagent])
}

@Test func aSubagentsStopPromptOrEndNeverClearsAnything() throws {
    var inbox = AgentInbox()
    let main = try waiting(&inbox, permission(session("s1"), inputKey: bashLs), connection: 1)
    let subagent = try waiting(&inbox, permission(session("s1", agent: "sub-1"), inputKey: bashPwd), connection: 2)
    let sub = session("s1", agent: "sub-1")

    for event in [stop(sub), stop(sub, background: true), prompt(sub), sessionEnd(sub)] {
        let result = inbox.feed(event, at: t0.addingTimeInterval(100))
        #expect(result == AgentInboxResult())
        #expect(inbox.pending == [main, subagent])
    }
}

@Test func sessionEndClearsEveryCardOfThatSession() throws {
    var inbox = AgentInbox()
    let main = try waiting(&inbox, permission(session("s1"), inputKey: bashLs), connection: 1)
    let subagent = try waiting(&inbox, permission(session("s1", agent: "sub-1"), inputKey: bashPwd), connection: 2)
    let asked = try waiting(&inbox, question(session("s1")), connection: 3)
    let other = try waiting(&inbox, permission(session("s2")), connection: 4)

    let result = inbox.feed(sessionEnd(session("s1")))
    #expect(result.cleared == [main, subagent, asked], "the subagent's and the question card too")
    #expect(inbox.pending == [other])
}

@Test func noSessionOtherThanTheEventsOwnIsEverCleared() throws {
    var inbox = AgentInbox()
    // Session B holds cards that every event below would clear if it had come from B.
    let b = session("B")
    let permissionCard = try waiting(&inbox, permission(b, tool: "Bash", toolUseID: "u1", inputKey: bashLs), connection: 1)
    let noIDCard = try waiting(&inbox, permission(b, tool: "Bash", toolUseID: nil, inputKey: bashLs), connection: 2)
    let questionCard = try waiting(&inbox, question(b), connection: 3)
    let subagentCard = try waiting(&inbox, permission(session("B", agent: "sub-1"), inputKey: bashPwd), connection: 4)
    let all = [permissionCard, noIDCard, questionCard, subagentCard]

    let a = session("A")
    let aSub = session("A", agent: "sub-1")
    let events = [
        toolFinished(a, toolUseID: "u1", tool: "Bash", inputKey: bashLs),
        toolFinished(a, toolUseID: nil, tool: "Bash", inputKey: bashLs),
        toolFinished(a, toolUseID: nil, tool: "AskUserQuestion", inputKey: nil),
        toolFinished(aSub, toolUseID: "u1", tool: "Bash", inputKey: bashLs),
        prompt(a), stop(a), stop(a, background: true), sessionEnd(a),
        prompt(aSub), stop(aSub), sessionEnd(aSub),
    ]
    for event in events {
        #expect(inbox.feed(event, at: t0.addingTimeInterval(5)).cleared.isEmpty)
        #expect(inbox.pending == all)
    }
    // A connection closing takes only the cards of that connection.
    #expect(inbox.connectionClosed(99).isEmpty)
    #expect(inbox.pending == all)
}

@Test func aSubagentEventUsesTheParentSessionsCards() throws {
    var inbox = AgentInbox()
    let sub = session("s1", agent: "sub-1")

    // A card made by a subagent keeps its agent and belongs to the parent's session.
    let subCard = try waiting(&inbox, permission(sub, tool: "Bash", inputKey: bashLs), connection: 1)
    #expect(subCard.session.agentID == "sub-1")
    #expect(subCard.session.sessionID == "s1")

    // The main agent's tool finishing clears it (a tool finishing from any agent clears its matching card)...
    #expect(inbox.feed(toolFinished(session("s1"), tool: "Bash", inputKey: bashLs)).cleared == [subCard])

    // ...and a subagent's tool finishing clears the main agent's card the same way.
    let mainCard = try waiting(&inbox, permission(session("s1"), tool: "Bash", inputKey: bashPwd), connection: 2)
    #expect(inbox.feed(toolFinished(sub, tool: "Bash", inputKey: bashPwd)).cleared == [mainCard])
    #expect(inbox.pending.isEmpty)

    // The main agent's Stop leaves the subagent's card; the session ending takes it.
    let again = try waiting(&inbox, permission(sub, tool: "Bash", inputKey: bashLs), connection: 3)
    #expect(inbox.feed(stop(session("s1"))).cleared.isEmpty)
    #expect(inbox.pending == [again])
    #expect(inbox.feed(sessionEnd(session("s1"))).cleared == [again])
}

// MARK: Questions

@Test func aQuestionCardIsClearedByTheAskUserQuestionToolFinishingOldestFirst() throws {
    var inbox = AgentInbox()
    let first = try waiting(&inbox, question(session("s1"), text: "First?", options: ["Yes", "No"], answerable: true), connection: 1)
    let permissionCard = try waiting(&inbox, permission(session("s1")), connection: 2, at: t0.addingTimeInterval(1))
    let second = try waiting(&inbox, question(session("s1"), text: "Second?", options: ["X", "Y", "Z"], answerable: false), connection: 3, at: t0.addingTimeInterval(2))
    let otherSession = try waiting(&inbox, question(session("s2")), connection: 4, at: t0.addingTimeInterval(3))

    // What the card carries.
    #expect(first.kind == .question)
    #expect(first.detail == "First?")
    #expect(first.options == ["Yes", "No"])
    #expect(first.answerable && !second.answerable)
    #expect(first.toolUseID == nil && first.inputKey == nil)
    #expect(first.connection == 1)

    // Another tool finishing leaves a question alone.
    #expect(inbox.feed(toolFinished(session("s1"), tool: "Read", inputKey: "{}")).cleared.isEmpty)

    // AskUserQuestion finishing clears the oldest question of that session, one at a time, and no permission card.
    let ended = toolFinished(session("s1"), toolUseID: "toolu_q", tool: "AskUserQuestion", inputKey: nil)
    #expect(inbox.feed(ended).cleared == [first])
    #expect(inbox.pending == [permissionCard, second, otherSession])
    #expect(inbox.feed(ended).cleared == [second])
    #expect(inbox.pending == [permissionCard, otherSession])
    #expect(inbox.feed(ended).cleared.isEmpty, "the other session's question is not this session's")
    #expect(inbox.pending == [permissionCard, otherSession])
}

// MARK: Expiry and removal

@Test func aPermissionCardAndAQuestionCardBothExpireAfter600Seconds() throws {
    #expect(AgentLimits.requestLifetime == 600)
    var inbox = AgentInbox()
    let asked = try waiting(&inbox, permission(), connection: 1, at: t0)
    let questioned = try waiting(&inbox, question(), connection: 2, at: t0.addingTimeInterval(100))

    #expect(inbox.expire(at: t0.addingTimeInterval(599)).isEmpty)
    #expect(inbox.pending == [asked, questioned])
    #expect(inbox.expire(at: t0.addingTimeInterval(600)) == [asked], "600 seconds after it was created")
    #expect(inbox.pending == [questioned])
    #expect(inbox.expire(at: t0.addingTimeInterval(699)).isEmpty, "a question lives 600 seconds too, counted from its own start")
    #expect(inbox.expire(at: t0.addingTimeInterval(700)) == [questioned])
    #expect(inbox.pending.isEmpty)
    #expect(inbox.expire(at: t0.addingTimeInterval(5_000)).isEmpty)
}

@Test func aClockThatWentBackwardsExpiresNothing() throws {
    var inbox = AgentInbox()
    let card = try waiting(&inbox, permission(), connection: 1, at: t0)
    #expect(inbox.expire(at: t0.addingTimeInterval(-1_000)).isEmpty)
    #expect(inbox.pending == [card])
}

@Test func removingACardByIDTakesOnlyThatPendingCard() throws {
    var inbox = AgentInbox()
    let first = try waiting(&inbox, permission(inputKey: bashLs), connection: 1)
    let second = try waiting(&inbox, permission(inputKey: bashPwd), connection: 2)

    #expect(inbox.remove(cardID: "no-such-card") == nil)
    #expect(inbox.pending == [first, second])
    #expect(inbox.remove(cardID: first.id) == first)
    #expect(inbox.pending == [second])
    #expect(inbox.remove(cardID: first.id) == nil, "already gone")
    // The connection of a removed card ending later finds nothing.
    #expect(inbox.connectionClosed(1).isEmpty)
    #expect(inbox.pending == [second])
}

// MARK: Finished turns

@Test func aTurnOf19SecondsIsNeverAnnounced() {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(), at: t0)
    let result = inbox.feed(stop(), frontmost: browserApp, at: t0.addingTimeInterval(19))
    #expect(result.announceFinished == nil)
    #expect(result.added == nil)
    #expect(inbox.recent.isEmpty, "a quick reply is not even listed")
}

@Test func aTurnOf20SecondsIsRecordedAndAnnouncedWhenItsAppIsNotFrontmost() throws {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(session("s1", app: terminalApp)), at: t0)
    let finishedAt = t0.addingTimeInterval(20)
    let result = inbox.feed(stop(session("s1", app: terminalApp)), frontmost: browserApp, label: "Fix login", at: finishedAt)

    let card = try #require(result.announceFinished)
    #expect(card.kind == .finished)
    #expect(card.label == "Fix login")
    #expect(card.title.contains("finished"))
    #expect(card.session == session("s1", app: terminalApp))
    #expect(card.connection == nil)
    #expect(card.createdAt == finishedAt)
    #expect(!card.id.isEmpty)
    #expect(inbox.recent == [card])
    #expect(inbox.pending.isEmpty, "a finished turn is never something to answer")
    #expect(result.added == nil)
}

@Test func aTurnOf60SecondsWithItsAppFrontmostIsRecordedButNotAnnounced() throws {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(session("s1", app: terminalApp)), at: t0)
    let result = inbox.feed(stop(session("s1", app: terminalApp)), frontmost: terminalApp, at: t0.addingTimeInterval(60))

    #expect(result.announceFinished == nil)
    let card = try #require(inbox.recent.first)
    #expect(inbox.recent.count == 1)
    #expect(card.kind == .finished && card.createdAt == t0.addingTimeInterval(60))
    #expect(inbox.pending.isEmpty)
}

@Test func aSessionWithNoKnownAppCountsAsNotFrontmostSoItsFinishIsAnnounced() throws {
    // frontmost is some app, the session has none (tmux, ssh); and frontmost unknown too.
    for frontmost in [terminalApp, nil] {
        var inbox = AgentInbox()
        _ = inbox.feed(prompt(session("s1", app: nil)), at: t0)
        let result = inbox.feed(stop(session("s1", app: nil)), frontmost: frontmost, at: t0.addingTimeInterval(30))
        let card = try #require(result.announceFinished)
        #expect(inbox.recent == [card])
    }
}

@Test func aFinishIsAnnouncedWhenNoAppIsKnownToBeFrontmost() throws {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(), at: t0)
    let result = inbox.feed(stop(), frontmost: nil, at: t0.addingTimeInterval(30))
    let card = try #require(result.announceFinished)
    #expect(card == inbox.recent.first)
}

@Test func aStopWithNoPromptBeforeItNeverMakesAFinishedCard() {
    var inbox = AgentInbox()
    let result = inbox.feed(stop(), frontmost: browserApp, at: t0.addingTimeInterval(500))
    #expect(result == AgentInboxResult())
    #expect(inbox.recent.isEmpty)

    // Another session's prompt is no start for this session.
    _ = inbox.feed(prompt(session("other")), at: t0)
    #expect(inbox.feed(stop(session("s1")), frontmost: browserApp, at: t0.addingTimeInterval(600)).announceFinished == nil)
    #expect(inbox.recent.isEmpty)
}

@Test func aTurnStartIsUsedOnce() {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(), at: t0)
    #expect(inbox.feed(stop(), frontmost: browserApp, at: t0.addingTimeInterval(30)).announceFinished != nil)
    #expect(inbox.feed(stop(), frontmost: browserApp, at: t0.addingTimeInterval(90)).announceFinished == nil, "the second Stop has no start left")
    #expect(inbox.recent.count == 1)
}

@Test func theLatestPromptStartsTheTurn() {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(), at: t0)
    _ = inbox.feed(prompt(), at: t0.addingTimeInterval(50))
    // 10 seconds since the latest prompt, 60 since the first.
    #expect(inbox.feed(stop(), frontmost: browserApp, at: t0.addingTimeInterval(60)).announceFinished == nil)
    #expect(inbox.recent.isEmpty)
}

@Test func theTurnsOfTwoSessionsAreTimedApart() throws {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(session("s1")), at: t0)
    _ = inbox.feed(prompt(session("s2")), at: t0.addingTimeInterval(40))
    // s2 has run 10 seconds, s1 has run 50.
    #expect(inbox.feed(stop(session("s2")), frontmost: browserApp, at: t0.addingTimeInterval(50)).announceFinished == nil)
    let card = try #require(inbox.feed(stop(session("s1")), frontmost: browserApp, at: t0.addingTimeInterval(50)).announceFinished)
    #expect(card.session.sessionID == "s1")
}

@Test func aSubagentNeverStartsOrEndsATurn() throws {
    var inbox = AgentInbox()
    let sub = session("s1", agent: "sub-1")
    _ = inbox.feed(prompt(session("s1")), at: t0)
    // A subagent's prompt does not restart the clock, its Stop does not end the turn, its SessionEnd forgets nothing.
    #expect(inbox.feed(prompt(sub), at: t0.addingTimeInterval(40)) == AgentInboxResult())
    #expect(inbox.feed(stop(sub), frontmost: browserApp, at: t0.addingTimeInterval(50)) == AgentInboxResult())
    #expect(inbox.feed(sessionEnd(sub), at: t0.addingTimeInterval(55)) == AgentInboxResult())
    #expect(inbox.recent.isEmpty)

    let result = inbox.feed(stop(session("s1")), frontmost: browserApp, at: t0.addingTimeInterval(60))
    let card = try #require(result.announceFinished)
    #expect(card.createdAt == t0.addingTimeInterval(60), "the whole 60 seconds, from the main agent's prompt")

    // A subagent's Stop alone, with no main-agent prompt, records nothing either.
    var bare = AgentInbox()
    #expect(bare.feed(stop(sub), frontmost: browserApp, at: t0.addingTimeInterval(500)) == AgentInboxResult())
    #expect(bare.recent.isEmpty)
}

@Test func theSessionEndingForgetsItsTurnStart() {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(), at: t0)
    _ = inbox.feed(sessionEnd(), at: t0.addingTimeInterval(5))
    #expect(inbox.feed(stop(), frontmost: browserApp, at: t0.addingTimeInterval(60)).announceFinished == nil)
    #expect(inbox.recent.isEmpty)
}

@Test func aStopWithBackgroundTasksRunningIsNeitherRecordedNorAnnounced() throws {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(), at: t0)
    let result = inbox.feed(stop(background: true), frontmost: browserApp, at: t0.addingTimeInterval(60))
    #expect(result.announceFinished == nil)
    #expect(result.added == nil)
    #expect(inbox.recent.isEmpty)
}

@Test func aTurnPausedForBackgroundTasksIsTimedFromItsPromptWhenItFinallyStops() throws {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(), at: t0)
    _ = inbox.feed(stop(background: true), frontmost: browserApp, at: t0.addingTimeInterval(30))
    // The pause did not use up the turn's start: the real end is measured from the prompt.
    let result = inbox.feed(stop(background: false), frontmost: browserApp, at: t0.addingTimeInterval(120))
    let card = try #require(result.announceFinished)
    #expect(card.createdAt == t0.addingTimeInterval(120))
    #expect(inbox.recent == [card])
}

@Test func recentKeepsTheNewest20() {
    var inbox = AgentInbox()
    for turn in 0..<25 {
        let start = t0.addingTimeInterval(Double(turn) * 100)
        _ = inbox.feed(prompt(), at: start)
        _ = inbox.feed(stop(), frontmost: terminalApp, label: "turn \(turn)", at: start.addingTimeInterval(30))
    }
    #expect(inbox.recent.count == 20)
    #expect(inbox.recent.map(\.label) == (5..<25).reversed().map { "turn \($0)" }, "newest first, the oldest five dropped")
    #expect(Set(inbox.recent.map(\.id)).count == 20)
    #expect(inbox.recent.allSatisfy { $0.kind == .finished && $0.connection == nil })
    #expect(inbox.pending.isEmpty)
}

@Test func expiryAndConnectionClosesLeaveTheRecentFinishesAlone() throws {
    var inbox = AgentInbox()
    _ = inbox.feed(prompt(), at: t0)
    _ = inbox.feed(stop(), frontmost: terminalApp, at: t0.addingTimeInterval(30))
    let recent = inbox.recent
    #expect(recent.count == 1)

    #expect(inbox.expire(at: t0.addingTimeInterval(10_000)).isEmpty)
    #expect(inbox.connectionClosed(0).isEmpty)
    #expect(inbox.remove(cardID: try #require(recent.first).id) == nil, "a finished card is not pending, so it cannot be removed")
    #expect(inbox.recent == recent)
}
