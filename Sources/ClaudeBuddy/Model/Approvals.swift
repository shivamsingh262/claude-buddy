import Foundation

/// Approve or deny a permission prompt from the buddy. Opt-in (Settings › Advanced, and
/// install-hooks.sh --with-approvals): hooks/claude-buddy-approve.sh asks, over POST /approve, and
/// waits for the answer. Everything here lives in memory: a pending approval is never saved, and
/// is not in GET /state. See docs/PROTOCOL.md.

enum ApprovalDecision: String, Equatable, Sendable {
    case allow, deny
}

/// What the approval hook sends: which session and tool, and ONE line saying what the call does (the
/// command, path, URL or search), already cut by the hook. Never the rest of the tool input.
struct ApprovalRequest: Decodable, Equatable, Sendable {
    /// What fits on the card; the hook cuts at the same length and says so with `truncated`.
    static let maxSummary = 400
    static let maxToolName = 100

    let sessionId: String
    let toolName: String
    let agentId: String?
    /// One line, no control characters. Empty when the tool has nothing to show (the card says so).
    let summary: String
    /// The call was longer than what's shown, so it can't be reviewed here: no Allow.
    let truncated: Bool

    init(sessionId: String, toolName: String, agentId: String? = nil, summary: String = "", truncated: Bool = false) {
        self.sessionId = sessionId
        self.toolName = toolName
        self.agentId = agentId
        self.summary = summary
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId = "session_id", toolName = "tool_name", agentId = "agent_id", summary, truncated
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        toolName = try c.decode(String.self, forKey: .toolName)
        agentId = try c.decodeIfPresent(String.self, forKey: .agentId)
        let raw = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        // Whatever the hook did, what's shown is one clean line of at most maxSummary characters; a
        // longer one (a hand-made request, say) counts as cut.
        let clean = Self.oneLine(raw)
        summary = String(clean.prefix(Self.maxSummary))
        truncated = (try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false) || clean.count > Self.maxSummary
    }

    var isValid: Bool {
        !sessionId.isEmpty && sessionId.count <= 256 && !toolName.isEmpty && toolName.count <= Self.maxToolName
            && (agentId?.count ?? 0) <= 256
    }

    /// The tool's name as the card shows it; an MCP tool ("mcp__github__create_issue") by its own name.
    var toolLabel: String {
        let name = toolName.hasPrefix("mcp__") ? toolName.components(separatedBy: "__").last ?? toolName : toolName
        return SessionStore.sanitized(name, maxLength: 40) ?? "a tool"
    }

    /// Control characters become spaces, except line breaks, which show as ⏎ (a CRLF as one) so that a second
    /// command on the next line is visible. Runs of spaces are kept: they can be part of what's being run.
    static func oneLine(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var previousBreak = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                if !previousBreak { out += " ⏎ " }
                previousBreak = true
                continue
            }
            previousBreak = false
            // Control characters, and the invisible format characters that can make text read differently
            // from what it is (bidi overrides, zero-width joiners).
            let category = scalar.properties.generalCategory
            out.unicodeScalars.append(category == .control || category == .format ? " " : scalar)
        }
        return out
    }
}

/// The way back to one held POST /approve request: answers it once, or learns it's gone.
/// `send(nil)` means "no decision": Claude Code's own prompt in the terminal decides.
final class ApprovalReply: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: ((ApprovalDecision?) -> Void)?
    /// Called on the main actor when the connection closed before an answer went out (the hook was
    /// stopped: you answered in the terminal, or Claude Code quit).
    var onClose: (@MainActor () -> Void)?

    init(answer: @escaping (ApprovalDecision?) -> Void) {
        self.answer = answer
    }

    /// Answers, unless it already was (or the connection is gone).
    func send(_ decision: ApprovalDecision?) {
        lock.lock()
        let answer = answer
        self.answer = nil
        lock.unlock()
        answer?(decision)
    }

    /// The connection closed on its own.
    func connectionClosed() {
        lock.lock()
        let wasOpen = answer != nil
        answer = nil
        lock.unlock()
        guard wasOpen else { return }
        Task { @MainActor in self.onClose?() }
    }
}

/// The permission prompts waiting for you in the buddy, oldest first.
@MainActor
final class ApprovalCenter: ObservableObject {
    /// More than this at once and the rest are left to the terminal.
    nonisolated static let maxPending = 8
    /// How long a card waits before the terminal gets the decision back. Shorter than the hook's own
    /// wait (140 s), which is shorter than the timeout install-hooks.sh sets (150 s).
    nonisolated static let maxAge: TimeInterval = 120
    /// Allow does nothing for this long after a card appears, so a click aimed at something else
    /// (the card appears under the pointer) can't approve it.
    nonisolated static let armDelay: TimeInterval = 0.8

    struct Pending: Identifiable, Equatable {
        let id: UUID
        let request: ApprovalRequest
        let arrivedAt: Date

        func canAllow(now: Date) -> Bool {
            !request.truncated && now.timeIntervalSince(arrivedAt) >= ApprovalCenter.armDelay
        }
    }

    @Published private(set) var pending: [Pending] = []
    private var replies: [UUID: ApprovalReply] = [:]

    /// Whether approving from the buddy is turned on (Settings). While it's off every request is
    /// answered at once with "no decision".
    var isEnabled: () -> Bool = { false }

    /// You answered Allow or Deny on a card (not "Ask in Terminal", and not a card that went stale), and no
    /// other card of that session is still waiting: Claude Code carries on, so the session is no longer
    /// "Needs you". A denial sends no event of its own, so without this it would stay that way.
    var onAnswered: (_ session: String, _ decision: ApprovalDecision) -> Void = { _, _ in }

    /// A request from the hook. Taken, or answered "no decision" right away.
    func request(_ request: ApprovalRequest, reply: ApprovalReply, now: Date = Date()) {
        guard isEnabled(), pending.count < Self.maxPending else { return reply.send(nil) }
        let item = Pending(id: UUID(), request: request, arrivedAt: now)
        pending.append(item)
        replies[item.id] = reply
        reply.onClose = { [weak self] in self?.forget(item.id) }
        let id = item.id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxAge))
            self?.decide(id, nil)
        }
    }

    /// Your answer from the card. `nil`: decide in the terminal. An Allow that came too early, or for a
    /// call that was too long to review, is ignored (returns false); so is one for a card that's gone.
    @discardableResult
    func decide(_ id: UUID, _ decision: ApprovalDecision?, now: Date = Date()) -> Bool {
        guard let item = pending.first(where: { $0.id == id }) else { return false }
        if decision == .allow, !item.canAllow(now: now) { return false }
        remove(id)?.send(decision)
        if let decision, !pending.contains(where: { $0.request.sessionId == item.request.sessionId }) {
            onAnswered(item.request.sessionId, decision)
        }
        return true
    }

    /// The session moved on (the tool ran or failed, the turn ended or was interrupted, a new prompt
    /// was sent): whatever was asked of you is settled, in the terminal or otherwise. The hooks still
    /// waiting get "no decision" and exit.
    func settle(session: String) {
        for item in pending where item.request.sessionId == session {
            remove(item.id)?.send(nil)
        }
    }

    /// Everything goes back to the terminal (approving was turned off, or the app is quitting).
    func settleAll() {
        for item in pending { remove(item.id)?.send(nil) }
    }

    /// Events after which a session's open cards are stale. Not PreToolUse or PermissionRequest (the
    /// next prompt's own events), and not Notification.
    nonisolated static let settlingEvents: Set<String> = ["PostToolUse", "PostToolUseFailure", "Interrupt", "Stop", "StopFailure",
                                              "SessionEnd", "UserPromptSubmit"]

    func eventArrived(_ event: HookEvent) {
        guard Self.settlingEvents.contains(event.hookEventName) else { return }
        settle(session: event.sessionId)
    }

    /// The connection went away by itself.
    private func forget(_ id: UUID) {
        remove(id)
    }

    @discardableResult
    private func remove(_ id: UUID) -> ApprovalReply? {
        pending.removeAll { $0.id == id }
        return replies.removeValue(forKey: id)
    }
}
