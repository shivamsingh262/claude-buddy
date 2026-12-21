import Foundation
import Testing
@testable import ClaudeBuddy

private let t0 = Date(timeIntervalSince1970: 1_000_000)

struct ApprovalRequestTests {
    func decode(_ json: String) throws -> ApprovalRequest {
        try JSONDecoder().decode(ApprovalRequest.self, from: Data(json.utf8))
    }

    @Test func decodesWhatTheHookSends() throws {
        let r = try decode(#"{"session_id":"s1","tool_name":"Bash","agent_id":"a1","summary":"ls -la","truncated":false}"#)
        #expect(r == ApprovalRequest(sessionId: "s1", toolName: "Bash", agentId: "a1", summary: "ls -la"))
        #expect(r.isValid)
    }

    @Test func summaryAndAgentAreOptional() throws {
        let r = try decode(#"{"session_id":"s1","tool_name":"mcp__github__create_issue"}"#)
        #expect(r.summary == "" && r.agentId == nil && !r.truncated)
        #expect(r.toolLabel == "create_issue")
    }

    @Test(arguments: [#"{"tool_name":"Bash"}"#, #"{"session_id":"s1"}"#, #"{"session_id":1,"tool_name":"Bash"}"#, "[]"])
    func incompleteRequestsDontDecode(_ json: String) {
        #expect(throws: (any Error).self) { try decode(json) }
    }

    @Test func validity() {
        #expect(!ApprovalRequest(sessionId: "", toolName: "Bash").isValid)
        #expect(!ApprovalRequest(sessionId: "s", toolName: "").isValid)
        #expect(!ApprovalRequest(sessionId: String(repeating: "x", count: 257), toolName: "Bash").isValid)
        #expect(!ApprovalRequest(sessionId: "s", toolName: String(repeating: "x", count: 101)).isValid)
        #expect(ApprovalRequest(sessionId: "s", toolName: "Bash").isValid)
    }

    /// What the card shows is cleaned again here, whatever sent it.
    @Test func summaryIsOneCleanLine() throws {
        let r = try decode(#"{"session_id":"s","tool_name":"Bash","summary":"echo a\nrm -rf x\r\nls\u0007\tdone"}"#)
        #expect(r.summary == "echo a ⏎ rm -rf x ⏎ ls  done")
    }

    @Test func invisibleFormattingCharactersAreNotShown() {
        // A right-to-left override can make a command read differently from what runs.
        #expect(ApprovalRequest.oneLine("rm \u{202E}fdp.txt") == "rm  fdp.txt")
        #expect(ApprovalRequest.oneLine("a\u{200B}b") == "a b")
    }

    @Test func aLongSummaryIsCutAndCountsAsCut() throws {
        let long = String(repeating: "a", count: ApprovalRequest.maxSummary + 50)
        let r = try decode(#"{"session_id":"s","tool_name":"Bash","summary":"\#(long)"}"#)
        #expect(r.summary.count == ApprovalRequest.maxSummary)
        #expect(r.truncated)
        let exact = String(repeating: "a", count: ApprovalRequest.maxSummary)
        #expect(try !decode(#"{"session_id":"s","tool_name":"Bash","summary":"\#(exact)"}"#).truncated)
    }

    @Test func theHooksOwnTruncationFlagIsKept() throws {
        #expect(try decode(#"{"session_id":"s","tool_name":"Bash","summary":"short","truncated":true}"#).truncated)
    }
}

@MainActor
struct ApprovalCenterTests {
    final class Answers {
        var all: [ApprovalDecision?] = []
        func reply() -> ApprovalReply { ApprovalReply { [self] in all.append($0) } }
    }

    let center = ApprovalCenter()
    let answers = Answers()

    init() { center.isEnabled = { true } }

    func ask(_ session: String = "s1", summary: String = "ls", truncated: Bool = false, at seconds: TimeInterval = 0,
             into answers: Answers? = nil) {
        center.request(ApprovalRequest(sessionId: session, toolName: "Bash", summary: summary, truncated: truncated),
                       reply: (answers ?? self.answers).reply(), now: t0.addingTimeInterval(seconds))
    }

    func settleMainActor() async { for _ in 0..<5 { await Task.yield() } }

    @Test func whileOffEveryRequestGoesBackToTheTerminalAtOnce() {
        center.isEnabled = { false }
        ask()
        #expect(center.pending.isEmpty)
        #expect(answers.all.count == 1 && answers.all[0] == nil)
    }

    @Test func aRequestWaitsForYou() {
        ask()
        #expect(center.pending.count == 1)
        #expect(center.pending[0].request.sessionId == "s1")
        #expect(answers.all.isEmpty)
    }

    @Test func allowAnswersOnceAfterTheArmingDelay() throws {
        ask()
        let id = center.pending[0].id
        #expect(!center.decide(id, .allow, now: t0.addingTimeInterval(0.2)))   // too soon: a stray click
        #expect(center.pending.count == 1 && answers.all.isEmpty)
        #expect(center.decide(id, .allow, now: t0.addingTimeInterval(ApprovalCenter.armDelay + 0.01)))
        #expect(answers.all == [.allow])
        #expect(center.pending.isEmpty)
        #expect(!center.decide(id, .deny, now: t0.addingTimeInterval(5)))      // already answered
        #expect(answers.all == [.allow])
    }

    @Test func denyAndTheTerminalNeedNoDelay() {
        ask()
        ask("s2")
        #expect(center.decide(center.pending[0].id, .deny, now: t0))
        #expect(center.decide(center.pending[0].id, nil, now: t0))
        #expect(answers.all == [.deny, nil])
        #expect(center.pending.isEmpty)
    }

    @Test func aCallTooLongToReviewCantBeAllowed() {
        ask(truncated: true)
        let id = center.pending[0].id
        #expect(!center.pending[0].canAllow(now: t0.addingTimeInterval(60)))
        #expect(!center.decide(id, .allow, now: t0.addingTimeInterval(60)))
        #expect(answers.all.isEmpty)
        #expect(center.decide(id, .deny, now: t0.addingTimeInterval(60)))
        #expect(answers.all == [.deny])
    }

    @Test func atMostEightWaitAndTheRestGoToTheTerminal() {
        for i in 0..<ApprovalCenter.maxPending { ask("s\(i)") }
        #expect(center.pending.count == ApprovalCenter.maxPending && answers.all.isEmpty)
        ask("overflow")
        #expect(center.pending.count == ApprovalCenter.maxPending)
        #expect(answers.all.count == 1 && answers.all[0] == nil)
    }

    @Test func aSessionMovingOnSettlesItsCards() {
        let other = Answers()
        ask("s1")
        ask("s2", into: other)
        center.eventArrived(event("PostToolUse", "s1"))
        #expect(answers.all.count == 1 && answers.all[0] == nil)
        #expect(center.pending.map(\.request.sessionId) == ["s2"] && other.all.isEmpty)
    }

    @Test(arguments: ["PostToolUse", "PostToolUseFailure", "Interrupt", "Stop", "StopFailure", "SessionEnd", "UserPromptSubmit"])
    func theseEventsSettle(_ name: String) {
        ask()
        center.eventArrived(event(name))
        #expect(center.pending.isEmpty)
        #expect(answers.all.count == 1 && answers.all[0] == nil)
    }

    /// The prompt's own events arrive alongside the request, and must not cancel it.
    @Test(arguments: ["PreToolUse", "PermissionRequest", "Notification", "SubagentStart", "SessionStart", "PostCompact"])
    func otherEventsLeaveThemBe(_ name: String) {
        ask()
        center.eventArrived(event(name))
        #expect(center.pending.count == 1 && answers.all.isEmpty)
    }

    @Test func settleAllEmptiesEverything() {
        ask("s1")
        ask("s2")
        center.settleAll()
        #expect(center.pending.isEmpty)
        #expect(answers.all.count == 2 && answers.all.allSatisfy { $0 == nil })
    }

    @Test func aClosedConnectionDropsTheCardWithoutAnswering() async {
        let reply = answers.reply()
        center.request(ApprovalRequest(sessionId: "s1", toolName: "Bash"), reply: reply, now: t0)
        #expect(center.pending.count == 1)
        reply.connectionClosed()
        await settleMainActor()
        #expect(center.pending.isEmpty)
        #expect(answers.all.isEmpty)
    }

    @Test func aReplyAnswersOnlyOnce() {
        let reply = answers.reply()
        reply.send(.allow)
        reply.send(.deny)
        reply.connectionClosed()
        #expect(answers.all == [.allow])
    }

    @Test func answeringAfterTheConnectionClosedDoesNothing() async {
        let reply = answers.reply()
        center.request(ApprovalRequest(sessionId: "s1", toolName: "Bash"), reply: reply, now: t0)
        let id = center.pending[0].id
        reply.connectionClosed()
        await settleMainActor()
        #expect(!center.decide(id, .deny, now: t0))
        #expect(answers.all.isEmpty)
    }

    // MARK: Telling the store

    final class Answered { var sessions: [String] = [] }

    func watchAnswers() -> Answered {
        let seen = Answered()
        center.onAnswered = { session, _ in seen.sessions.append(session) }
        return seen
    }

    @Test func anAllowOrADenyTellsTheStore() {
        let seen = watchAnswers()
        ask("s1")
        ask("s2")
        center.decide(center.pending[0].id, .deny, now: t0)
        center.decide(center.pending[0].id, .allow, now: t0.addingTimeInterval(5))
        #expect(seen.sessions == ["s1", "s2"])
    }

    @Test func theTerminalAnswerOrAStaleCardDoesNot() {
        let seen = watchAnswers()
        ask("s1")
        ask("s2")
        ask("s3")
        center.decide(center.pending[0].id, nil, now: t0)
        center.settle(session: "s2")
        center.settleAll()
        #expect(seen.sessions.isEmpty)
    }

    @Test func anAllowThatWasIgnoredDoesNot() {
        let seen = watchAnswers()
        ask("s1", truncated: true)
        ask("s2")
        center.decide(center.pending[0].id, .allow, now: t0.addingTimeInterval(60))   // too long to review
        center.decide(center.pending[1].id, .allow, now: t0.addingTimeInterval(0.1))  // too soon
        #expect(seen.sessions.isEmpty)
    }

    /// Two prompts of one session (subagents): the session still waits on the second.
    @Test func theSessionIsToldWhenItsLastCardIsAnswered() {
        let seen = watchAnswers()
        ask("s1")
        ask("s1")
        center.decide(center.pending[0].id, .deny, now: t0)
        #expect(seen.sessions.isEmpty)
        center.decide(center.pending[0].id, .deny, now: t0)
        #expect(seen.sessions == ["s1"])
    }

    // MARK: The session's state

    @Test func aDenialLeavesNoNeedsYouBehind() {
        let store = SessionStore()
        center.onAnswered = { session, _ in store.permissionAnswered(session: session, now: t0.addingTimeInterval(3)) }
        store.apply(event("UserPromptSubmit"), now: t0)
        store.apply(event("PermissionRequest", tool: "Bash"), now: t0.addingTimeInterval(1))
        ask("s1")
        #expect(store.sessions["s1"]?.isPermissionPrompt == true)
        center.decide(center.pending[0].id, .deny, now: t0.addingTimeInterval(2))
        #expect(store.sessions["s1"]?.state == .working)
    }

    @Test func answeringFromTheBuddyEndsTheNeedsYouState() {
        let store = SessionStore()
        store.apply(event("UserPromptSubmit"), now: t0)
        store.apply(event("PermissionRequest", tool: "Bash"), now: t0.addingTimeInterval(1))
        #expect(store.sessions["s1"]?.isPermissionPrompt == true)
        store.permissionAnswered(session: "s1", now: t0.addingTimeInterval(2))
        #expect(store.sessions["s1"]?.state == .working)
        #expect(store.sessions["s1"]?.pendingTool == nil)
    }

    @Test func answeringLeavesOtherStatesAlone() {
        let store = SessionStore()
        store.apply(event("UserPromptSubmit"), now: t0)
        store.apply(event("Stop"), now: t0.addingTimeInterval(1))
        store.permissionAnswered(session: "s1", now: t0.addingTimeInterval(2))
        #expect(store.sessions["s1"]?.state == .finished)
        store.permissionAnswered(session: "nobody", now: t0)   // unknown sessions are ignored
        #expect(store.sessions["nobody"] == nil)
    }
}

/// The held connection, over a real socket.
@MainActor
struct ApprovalServerTests {
    final class Box: @unchecked Sendable {
        var reply: ApprovalReply?
        var requests: [ApprovalRequest] = []
    }

    let body = #"{"session_id":"s1","tool_name":"Bash","summary":"ls -la"}"#

    func start(_ box: Box) async throws -> (HookServer, UInt16) {
        let port = try #require(HookServer.freePort())
        let server = HookServer(port: port, handlers: .init(
            event: { _ in }, sessions: { Data() }, state: { Data() }, failure: { _ in },
            approve: { request, reply in
                box.requests.append(request)
                box.reply = reply
            }))
        try server.start()
        for _ in 0..<60 where !(await ServerProbe.isListening(port: port)) { try await Task.sleep(for: .milliseconds(50)) }
        return (server, port)
    }

    func post(_ port: UInt16) -> Task<(Data, URLResponse), any Error> {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/approve")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        request.timeoutInterval = 30
        let session = URLSession(configuration: .ephemeral)
        return Task { try await session.data(for: request) }
    }

    func waitForReply(_ box: Box) async throws -> ApprovalReply {
        for _ in 0..<100 where box.reply == nil { try await Task.sleep(for: .milliseconds(50)) }
        return try #require(box.reply)
    }

    @Test func theAnswerComesBackOnTheHeldConnection() async throws {
        let box = Box()
        let (server, port) = try await start(box)
        defer { server.stop() }
        let call = post(port)
        let reply = try await waitForReply(box)
        #expect(box.requests.first == ApprovalRequest(sessionId: "s1", toolName: "Bash", summary: "ls -la"))
        reply.send(.allow)
        let (data, response) = try await call.value
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == #"{"decision":"allow"}"#)
    }

    @Test func denyAndNoDecision() async throws {
        for (decision, status, text) in [(ApprovalDecision.deny, 200, #"{"decision":"deny"}"#), (nil, 204, "")] {
            let box = Box()
            let (server, port) = try await start(box)
            let call = post(port)
            try await waitForReply(box).send(decision)
            let (data, response) = try await call.value
            #expect((response as? HTTPURLResponse)?.statusCode == status)
            #expect(String(decoding: data, as: UTF8.self) == text)
            server.stop()
        }
    }

    /// Requests are dropped after a few seconds of silence, but a request waiting for you is not silent.
    @Test func theConnectionOutlivesTheIdleTimeout() async throws {
        let box = Box()
        let (server, port) = try await start(box)
        defer { server.stop() }
        let call = post(port)
        let reply = try await waitForReply(box)
        try await Task.sleep(for: .seconds(6))
        reply.send(.deny)
        let (data, _) = try await call.value
        #expect(String(decoding: data, as: UTF8.self) == #"{"decision":"deny"}"#)
    }

    @Test func aHookThatHangsUpTellsTheApp() async throws {
        let box = Box()
        let (server, port) = try await start(box)
        defer { server.stop() }
        let call = post(port)
        let reply = try await waitForReply(box)
        var closed = false
        reply.onClose = { closed = true }
        call.cancel()
        for _ in 0..<100 where !closed { try await Task.sleep(for: .milliseconds(50)) }
        #expect(closed)
    }

    @Test func theDefaultHandlerDeclinesAtOnce() async throws {
        let port = try #require(HookServer.freePort())
        let server = HookServer(port: port, handlers: .init(event: { _ in }, sessions: { Data() }, state: { Data() }, failure: { _ in }))
        try server.start()
        defer { server.stop() }
        for _ in 0..<60 where !(await ServerProbe.isListening(port: port)) { try await Task.sleep(for: .milliseconds(50)) }
        let (_, response) = try await post(port).value
        #expect((response as? HTTPURLResponse)?.statusCode == 204)
    }
}
