import Foundation

/// Tracks every Claude Code session by session_id and derives what the buddy should show.
///
/// Hooks run in the background, so two events fired close together can arrive in either order.
/// The rules below are written to be safe under that: PostToolUse never overrides Stop, and events
/// for a session that just ended are ignored.
///
/// Running subagents are kept per session as a set keyed by agent_id, so a duplicate start or a
/// stop for an agent we never saw (Claude Code's own internal agents fire SubagentStop too) can't
/// skew the count. When the turn ends (Stop), every foreground subagent has finished, since the
/// turn waits for them: the ones still running are background agents, and are kept (marked as
/// such) until they stop. They expire if their stop event is lost.
///
/// A snoozed session is still tracked and listed, but doesn't drive the buddy, the badge or the
/// sounds until the snooze runs out or is lifted.
@MainActor
final class SessionStore: ObservableObject {
    struct Session: Identifiable, Codable {
        let id: String
        var cwd: String
        var terminal: TerminalInfo?
        var state: BuddyState = .idle
        var isError = false
        /// Where an acknowledged attention state goes back to (permission prompts resume work).
        var resumeState: BuddyState = .idle
        /// The tool a pending permission prompt is for, when known.
        var pendingTool: String?
        /// The subagent that asked (nil for the main agent), so its tools don't answer someone else's prompt.
        var pendingAgent: String?
        /// What a Notification said Claude is waiting for (sanitized and shortened).
        var waitingMessage: String?
        /// The checked-out git branch, as reported by the hook (validated).
        var branch: String?
        /// When the current turn began working; kept through permission prompts within the turn.
        var turnStartedAt: Date?
        /// Set by PreCompact, cleared by the next event (PostCompact or SessionStart follow it).
        var compactingSince: Date?
        /// Doesn't drive the buddy, badge or sounds until then.
        var snoozedUntil: Date?
        var changedAt: Date
        var lastEventAt: Date
        /// Subagents running in this session, by agent_id.
        var agents: [String: Subagent] = [:]
        // Signals from the hook (SessionSignals.swift).
        /// The usage limit the session rests on, until a prompt or the limit lifting wakes it.
        var limit: UsageLimit?
        /// Tool calls running now (PreToolUse without its PostToolUse yet), by tool_use_id.
        var tools: [String: RunningTool]?
        /// The todo list's progress, from the last TodoWrite, or from the task list below.
        var todo: TodoProgress?
        /// The task list (TaskCreate/TaskUpdate, which newer models use instead of TodoWrite): each task
        /// the hook reported, by id, and whether it's completed. `todo` is counted from it.
        var tasks: [String: Bool]?
        /// From the status line bridge (see SessionUsage.swift): context window in use (0–100), and cost so far.
        var contextPercent: Double?
        var costUSD: Double?
        /// Set for a command run with buddy-run rather than a Claude Code session (see Jobs.swift).
        var job: Job?

        var project: String {
            cwd.isEmpty ? "unknown" : URL(fileURLWithPath: cwd).lastPathComponent
        }

        /// "project · branch", or just the project outside a git repository. A job: "command · project".
        var baseName: String {
            if let job { return "\(job.command) · \(project)" }
            return branch.map { "\(project) · \(SessionStore.shortened($0, to: SessionStore.maxBranchLength))" } ?? project
        }

        var isSnoozed: Bool { snoozedUntil != nil }
        var backgroundCount: Int { agents.values.filter(\.isBackground).count }
        var isCompacting: Bool { compactingSince != nil }

        /// Waiting on a permission prompt (as opposed to "Done!" escalated, or an error).
        var isPermissionPrompt: Bool { state == .attention && !isError && resumeState == .working }

        /// The pending tool's name, safe to show; an MCP tool ("mcp__github__create_issue") by its own name.
        var toolLabel: String? {
            let name = pendingTool.map { $0.hasPrefix("mcp__") ? $0.components(separatedBy: "__").last ?? $0 : $0 }
            return SessionStore.sanitized(name, maxLength: 32)
        }

        /// How long the current turn has been working; nil unless it is working now.
        func workingFor(now: Date = Date()) -> TimeInterval? {
            guard state == .working, let turnStartedAt else { return nil }
            return max(0, now.timeIntervalSince(turnStartedAt))
        }

        func isLongRunning(now: Date = Date()) -> Bool {
            (workingFor(now: now) ?? 0) >= SessionStore.longRunningAfter
        }
    }

    /// A subagent that started (SubagentStart) and hasn't stopped yet.
    struct Subagent: Codable {
        var type: String?
        let startedAt: Date
        /// Refreshed by every hook fired inside the subagent (they carry its agent_id).
        var lastSeen: Date
        /// Still running when its turn ended (Stop): launched in the background.
        var isBackground = false
    }

    /// A mini clone to show: one running subagent, keyed "session/agent".
    struct RunningAgent: Equatable {
        let key: String
        let isBackground: Bool
    }

    static let staleAfter: TimeInterval = 3 * 60 * 60
    /// A subagent with no hook activity for this long lost its stop event; forget it.
    static let subagentStaleAfter: TimeInterval = 30 * 60
    private static let endedMemory: TimeInterval = 60
    /// A working turn this long gets a "long-running" hint in the list.
    nonisolated static let longRunningAfter: TimeInterval = 10 * 60
    nonisolated static let snoozeLength: TimeInterval = 30 * 60
    /// A compaction whose end we never heard about stops showing after this long.
    static let compactingStaleAfter: TimeInterval = 10 * 60
    nonisolated static let maxMessageLength = 80
    nonisolated static let maxBranchLength = 40

    @Published private(set) var sessions: [String: Session] = [:]
    /// The account's 5-hour and weekly usage windows, from the newest status line report of each (see
    /// RateLimits.swift). Not saved: the next report brings them back.
    @Published private(set) var rateLimits = RateLimits()
    private var endedAt: [String: Date] = [:]
    private var snoozeTimer: Timer?

    /// The session whose state the buddy shows: most urgent first, then most recent.
    /// Snoozed sessions don't count. A session resting on a usage limit ranks above other idle ones.
    var top: Session? {
        sessions.values.filter { !$0.isSnoozed }.max {
            ($0.state, $0.isLimited ? 1 : 0, $0.changedAt) < ($1.state, $1.isLimited ? 1 : 0, $1.changedAt)
        }
    }

    var waitingCount: Int { sessions.values.filter { $0.state.isWaiting && !$0.isSnoozed }.count }

    /// One entry per running subagent, the turns' own first (nearest the buddy, so a "+N" chip never
    /// hides them), then background ones, each oldest first: the buddy shows one mini clone each. Background
    /// agents show whatever the buddy shows, from every session that isn't snoozed, since they work
    /// on after their turn ends. The rest show only while the buddy itself shows working, from the
    /// working sessions, so they never compete with "Done!" or "Need you!".
    var runningAgents: [RunningAgent] {
        let buddyWorking = top?.state == .working
        return sessions.values
            .filter { !$0.isSnoozed }
            .flatMap { session in
                session.agents
                    .filter { $0.value.isBackground || (buddyWorking && session.state == .working) }
                    .map { (key: "\(session.id)/\($0.key)", agent: $0.value) }
            }
            .sorted { ($0.agent.isBackground ? 1 : 0, $0.agent.startedAt, $0.key) < ($1.agent.isBackground ? 1 : 0, $1.agent.startedAt, $1.key) }
            .map { RunningAgent(key: $0.key, isBackground: $0.agent.isBackground) }
    }

    /// Subagents still running in the background, over every session.
    var backgroundCount: Int {
        sessions.values.reduce(0) { $0 + $1.backgroundCount }
    }

    /// Changes whenever the buddy should restart its animations: a new top session or a new state.
    var displayKey: String {
        guard let top else { return "none" }
        return "\(top.id)|\(top.state.rawValue)|\(top.isError)|\(top.changedAt.timeIntervalSince1970)|\(top.isCompacting)"
    }

    /// What to call each session, by id: "project · branch", told apart when several would read the
    /// same (the parent folder for same-named folders, then a number for the same folder).
    var displayNames: [String: String] {
        var names: [String: String] = [:]
        for group in Dictionary(grouping: sessions.values, by: \.baseName).values {
            let byFolder = Dictionary(grouping: group, by: \.cwd)
            for same in byFolder.values {
                var label = same[0].baseName
                if byFolder.count > 1, !same[0].cwd.isEmpty {
                    let parent = URL(fileURLWithPath: same[0].cwd).deletingLastPathComponent().lastPathComponent
                    label = "\(parent)/\(label)"
                }
                for (i, session) in same.sorted(by: { $0.id < $1.id }).enumerated() {
                    names[session.id] = same.count > 1 ? "\(label) (\(i + 1))" : label
                }
            }
        }
        return names
    }

    func name(of session: Session) -> String { displayNames[session.id] ?? session.baseName }

    /// `now` is injectable so tests can exercise the time-based rules.
    func apply(_ event: HookEvent, now: Date = Date()) {
        if event.hookEventName == "SessionEnd" {
            sessions[event.sessionId] = nil
            endedAt[event.sessionId] = now
            return
        }
        if let ended = endedAt[event.sessionId] {
            // A straggler from a session that just ended; a new SessionStart (e.g. resume) revives it.
            guard event.hookEventName == "SessionStart" || now.timeIntervalSince(ended) > Self.endedMemory else { return }
            endedAt[event.sessionId] = nil
        }

        var session = sessions[event.sessionId]
            ?? Session(id: event.sessionId, cwd: "", changedAt: now, lastEventAt: now)
        let quietFor = now.timeIntervalSince(session.lastEventAt)
        // A subagent's hooks report its own folder (a worktree, say), not the session's: they name it
        // only until the main agent is heard from.
        if let cwd = event.cwd, !cwd.isEmpty, event.agentId == nil || session.cwd.isEmpty {
            session.cwd = cwd
            session.branch = Self.validBranch(event.gitBranch)
        }
        if let terminal = event.terminal { session.terminal = terminal }
        guard Self.updateJob(&session, with: event) else { return }
        session.lastEventAt = now
        if let agent = event.agentId {
            if session.agents[agent] != nil {
                session.agents[agent]?.lastSeen = now
            } else {
                adoptedAgent(agent, now: now, stopped: event.hookEventName == "SubagentStop")
            }
        }
        // Any later event means a compaction is over (PostCompact and SessionStart "compact" follow it).
        if event.hookEventName != "PreCompact" { session.compactingSince = nil }
        // Usage limits, running tools and todos (SessionSignals.swift); a limit can take the event over.
        if session.applySignals(event, now: now) {
            sessions[session.id] = session
            return
        }

        switch event.hookEventName {
        case "UserPromptSubmit":
            // A prompt sent mid-turn is queued into that turn; otherwise a new turn starts.
            if session.state != .working { session.turnStartedAt = nil }
            transition(&session, now: now, to: .working)
        case "Stop":
            // The turn waited for its foreground subagents, so the ones left run in the background.
            for id in session.agents.keys { session.agents[id]?.isBackground = true }
            transition(&session, now: now, to: .finished)
        case "StopFailure":
            session.agents = [:]
            transition(&session, now: now, to: .attention, error: true)
        case "SubagentStart":
            // A late start after Stop belongs to the turn that just ended (a background agent's
            // start comes long before Stop, when it's launched).
            guard let agent = event.agentId, session.state != .finished else { break }
            if session.agents[agent] == nil {
                session.agents[agent] = Subagent(type: event.agentType, startedAt: now, lastSeen: now)
            }
            // First sight of a session that was already mid-turn.
            if session.state == .idle { transition(&session, now: now, to: .working) }
        case "SubagentStop":
            if let agent = event.agentId { session.agents[agent] = nil }
        case "PermissionRequest":
            session.pendingTool = event.toolName
            session.pendingAgent = event.agentId
            session.waitingMessage = nil
            transition(&session, now: now, to: .attention, resume: .working)
        case "Notification":
            if event.isInformational {
                break
            } else if event.isIdlePrompt {
                if session.state == .finished {
                    // Only escalate an unanswered "Done!"; if you already looked, don't nag.
                    transition(&session, now: now, to: .attention)
                } else if session.isPermissionPrompt {
                    // Claude is back at its prompt, so the permission prompt is gone: it was denied in
                    // the terminal (a plain denial ends the turn without Stop or PostToolUse).
                    transition(&session, now: now, to: .idle)
                }
            } else {
                transition(&session, now: now, to: .attention, resume: .working)
                if session.state == .attention, let message = Self.sanitized(event.message) {
                    session.waitingMessage = message
                }
            }
        case "PostToolUse", "PostToolUseFailure":
            switch session.state {
            case .attention where session.isPermissionPrompt:
                // A tool finishing (or failing) after a permission prompt means it was approved in the
                // terminal. With parallel tool calls, or subagents, another tool may finish first, so
                // match the tool if known, and the agent that asked.
                if (session.pendingTool == nil || session.pendingTool == event.toolName)
                    && session.pendingAgent == event.agentId {
                    transition(&session, now: now, to: .working)
                }
            case .idle:
                // First sight of a session that was already mid-turn (e.g. the app just launched).
                transition(&session, now: now, to: .working)
            default:
                // Never override finished: a late PostToolUse can arrive after Stop.
                break
            }
        case "Interrupt":
            // The user cut the turn short (Esc, Ctrl-C, a permission prompt answered "no", a rewind) and
            // Claude is back at its prompt. Stop doesn't fire for that, so without this the session
            // would say "Working" (or "Need you!", for the prompt just denied) until the next prompt. It
            // isn't "Done!": nothing finished. The turn's own subagents went with it, background ones
            // carry on. A stray Interrupt that overtakes the next prompt heals on the next tool event.
            guard session.state == .working || session.isPermissionPrompt else { break }
            session.agents = session.agents.filter { $0.value.isBackground }
            transition(&session, now: now, to: .idle)
        case "PreCompact":
            session.compactingSince = now
        case "SessionStart" where event.source == "resume" || event.source == "clear":
            // A resumed session starts at its prompt, so a "Done!" or "Need you!" left from before is
            // stale, and so is "working" unless the last event was a moment ago (a prompt that overtook
            // this event).
            if session.state.isWaiting || (session.state == .working && quietFor > 5) {
                session.agents = [:]
                transition(&session, now: now, to: .idle)
            }
        default:
            // SessionStart (startup/compact), PostCompact and anything else only refresh metadata.
            break
        }
        session.settleSignals()
        sessions[session.id] = session
    }

    /// An event from a subagent this session never started. A conversation that is restarted or resumed
    /// mid-turn carries on under a new session_id, so its subagents' later hooks (their stop among them)
    /// arrive under that id while their start was under the old one. agent_ids are unique, so find the
    /// session that started it: refresh it there, or forget it when it stopped.
    private func adoptedAgent(_ agent: String, now: Date, stopped: Bool) {
        for (id, other) in sessions where other.agents[agent] != nil {
            if stopped {
                sessions[id]?.agents[agent] = nil
            } else {
                sessions[id]?.agents[agent]?.lastSeen = now
            }
        }
    }

    /// The user looked at this session: calm the buddy down.
    func acknowledge(_ id: String) {
        guard var session = sessions[id], session.state.isWaiting else { return }
        // A job that's done or failed has nothing more to come: once seen, it goes.
        if session.job != nil {
            sessions[id] = nil
            return
        }
        session.state = session.state == .attention ? session.resumeState : .idle
        session.isError = false
        session.pendingTool = nil
        session.pendingAgent = nil
        session.waitingMessage = nil
        if session.state != .working { session.turnStartedAt = nil }
        session.changedAt = Date()
        sessions[id] = session
    }

    func acknowledgeAll() {
        for id in sessions.keys { acknowledge(id) }
    }

    func removeStale(now: Date = Date()) {
        sessions = sessions.filter { now.timeIntervalSince($0.value.lastEventAt) < Self.staleAfter || $0.value.isRestingUntilReset(now: now) }
        sessions = sessions.filter { !Self.isLostJob($0.value, now: now) }
        for (id, session) in sessions where session.limitHasLifted(now: now) { sessions[id]?.limit = nil }
        let isStale = { (agent: Subagent) in now.timeIntervalSince(agent.lastSeen) >= Self.subagentStaleAfter }
        for (id, session) in sessions where session.agents.values.contains(where: isStale) {
            sessions[id]?.agents = session.agents.filter { !isStale($0.value) }
        }
        endedAt = endedAt.filter { now.timeIntervalSince($0.value) < Self.endedMemory }
        for (id, session) in sessions {
            if let since = session.compactingSince, now.timeIntervalSince(since) >= Self.compactingStaleAfter {
                sessions[id]?.compactingSince = nil
            }
        }
        expireSnoozes(now: now)
    }

    // MARK: Snooze

    func snooze(_ id: String, for duration: TimeInterval = SessionStore.snoozeLength, now: Date = Date()) {
        guard sessions[id] != nil else { return }
        sessions[id]?.snoozedUntil = now.addingTimeInterval(duration)
        scheduleSnoozeExpiry(now: now)
    }

    func unsnooze(_ id: String) {
        guard sessions[id]?.snoozedUntil != nil else { return }
        sessions[id]?.snoozedUntil = nil
        scheduleSnoozeExpiry(now: Date())
    }

    /// Lifts the snoozes that have run out, and sets a timer for the next one.
    func expireSnoozes(now: Date = Date()) {
        for (id, session) in sessions {
            if let until = session.snoozedUntil, until <= now { sessions[id]?.snoozedUntil = nil }
        }
        scheduleSnoozeExpiry(now: now)
    }

    private func scheduleSnoozeExpiry(now: Date) {
        snoozeTimer?.invalidate()
        snoozeTimer = nil
        guard let next = sessions.values.compactMap(\.snoozedUntil).min() else { return }
        snoozeTimer = Timer.scheduledTimer(withTimeInterval: max(1, next.timeIntervalSince(now)), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.expireSnoozes() }
        }
    }

    /// You answered a permission prompt from the buddy: Claude Code carries on (it runs the tool, or hears
    /// the denial), so the session is working again without waiting for the next hook event.
    func permissionAnswered(session id: String, now: Date = Date()) {
        guard var session = sessions[id], session.isPermissionPrompt else { return }
        transition(&session, now: now, to: .working)
        sessions[id] = session
    }

    private func transition(_ session: inout Session, now: Date, to state: BuddyState, error: Bool = false, resume: BuddyState = .idle) {
        guard session.state != state || session.isError != error else { return }
        session.state = state
        session.isError = error
        session.resumeState = resume
        if state != .attention {
            session.pendingTool = nil
            session.pendingAgent = nil
            session.waitingMessage = nil
        }
        // The turn's clock runs while working, and through a permission prompt within the turn.
        if state == .working {
            session.turnStartedAt = session.turnStartedAt ?? now
        } else if !(state == .attention && resume == .working) {
            session.turnStartedAt = nil
        }
        session.changedAt = now
    }
}

extension SessionStore {
    /// One line of plain text: control and format characters dropped, whitespace collapsed, cut to
    /// `maxLength` with an ellipsis. Nil when nothing is left.
    nonisolated static func sanitized(_ raw: String?, maxLength: Int = maxMessageLength) -> String? {
        guard let raw else { return nil }
        let text = raw.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !text.isEmpty else { return nil }
        return text.count > maxLength ? String(text.prefix(maxLength - 1)) + "…" : text
    }

    /// A branch name as the hook sends it, or nil if it doesn't look like one.
    nonisolated static func validBranch(_ raw: String?) -> String? {
        guard let raw, raw.range(of: "^[A-Za-z0-9._/+-]{1,255}$", options: .regularExpression) != nil,
              !raw.hasPrefix("-") else { return nil }
        return raw
    }

    /// Long names keep their start and end: "feature/very-long…-name".
    nonisolated static func shortened(_ text: String, to maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let head = (maxLength - 1) / 2
        return String(text.prefix(head)) + "…" + String(text.suffix(maxLength - 1 - head))
    }
}

extension SessionStore {
    /// Puts back the sessions saved by the last run, minus the ones past the staleness rules
    /// (a session or subagent that went quiet while the app wasn't running expires as usual).
    func restore(_ saved: [Session], now: Date = Date()) {
        sessions = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        removeStale(now: now)   // also lifts snoozes that ran out, and times the rest
    }
}

extension SessionStore {
    /// Read-only summary for `GET /sessions` (handy for scripts and debugging).
    func summaryJSON() -> Data {
        let formatter = ISO8601DateFormatter()
        let list = sessions.values.sorted { $0.changedAt > $1.changedAt }.map { s -> [String: Any] in
            let job: Any = s.job.map { ["command": $0.command, "exit_code": $0.exitCode ?? NSNull()] as [String: Any] } ?? NSNull()
            let fields: [String: Any] = [
                "session_id": s.id,
                "project": s.project,
                "name": name(of: s),
                "branch": s.branch ?? NSNull(),
                "waiting_for": (s.waitingMessage ?? s.pendingTool).map { $0 as Any } ?? NSNull(),
                "working_since": (s.state == .working ? s.turnStartedAt : nil).map { formatter.string(from: $0) } ?? NSNull(),
                "compacting": s.isCompacting,
                "snoozed_until": s.snoozedUntil.map { formatter.string(from: $0) } ?? NSNull(),
                "state": String(describing: s.state),
                "error": s.isError,
                "iterm_session_id": s.terminal?.itermSessionId ?? NSNull(),
                "terminal": s.terminal.flatMap { TerminalFocus.app(for: $0)?.name } ?? NSNull(),
                "changed_at": formatter.string(from: s.changedAt),
                "subagents": s.agents.values.sorted { $0.startedAt < $1.startedAt }.map { $0.type ?? "" },
                "background": s.backgroundCount,
                "context_percent": s.contextPercent.map { $0 as Any } ?? NSNull(),
                "cost_usd": s.costUSD.map { $0 as Any } ?? NSNull(),
                "job": job,
            ]
            return fields.merging(Self.signalDebugFields(s)) { $1 }
        }
        let body: [String: Any] = [
            "top": top.map { String(describing: $0.state) } ?? "idle",
            "waiting": waitingCount,
            "sessions": list,
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
    }
}

extension SessionStore {
    /// The usage windows that haven't reset since they were reported, as `GET /state` shows them:
    /// `{"five_hour": {"percent": 72, "resets_at": "2026-10-25T15:45:00Z"}, "seven_day": …}`, a window
    /// left out when unknown; null when none is known (an API plan, or no status line bridge).
    func rateLimitsJSON(now: Date) -> Any {
        let formatter = ISO8601DateFormatter()
        let current = rateLimits.current(now: now)
        var windows: [String: Any] = [:]
        for window in RateLimits.Window.allCases {
            guard let w = current[window] else { continue }
            windows[window.rawValue] = ["percent": w.percent, "resets_at": w.resetsAt.map { formatter.string(from: $0) } ?? NSNull()] as [String: Any]
        }
        return windows.isEmpty ? NSNull() : windows
    }
}

extension SessionStore {
    /// Compact, single-line JSON for `GET /state` and each `GET /events` message: what the buddy
    /// shows, for status bars and other integrations. Leaves out anything that changes on every
    /// event (like the last event's time), so an event that changes nothing visible gives the same
    /// bytes and the server doesn't push it again.
    func stateJSON(buddy: String?, now: Date = Date()) -> Data {
        let formatter = ISO8601DateFormatter()
        let list = sessions.values.sorted { ($0.changedAt, $0.id) > ($1.changedAt, $1.id) }.map { s -> [String: Any] in
            [
                "session_id": s.id,
                "project": s.project,
                "state": String(describing: s.state),
                "error": s.isError,
                "subagents": s.agents.count,
                "background": s.backgroundCount,
                "changed_at": formatter.string(from: s.changedAt),
                "context_percent": s.contextPercent.map { $0 as Any } ?? NSNull(),
                "cost_usd": s.costUSD.map { $0 as Any } ?? NSNull(),
                "kind": s.job == nil ? "session" : "job",
            ].merging(Self.signalFields(s)) { $1 }
        }
        let body: [String: Any] = [
            "top": top.map { String(describing: $0.state) } ?? "idle",
            "limited": top?.isLimited ?? false,
            "error": top?.isError ?? false,
            "project": top?.project ?? NSNull(),
            "waiting": waitingCount,
            "subagents": sessions.values.reduce(0) { $0 + $1.agents.count },
            "background": backgroundCount,
            "buddy": buddy ?? NSNull(),
            "rate_limits": rateLimitsJSON(now: now),
            "sessions": list,
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    }
}

extension SessionStore.Subagent {
    private enum CodingKeys: String, CodingKey { case type, startedAt, lastSeen, isBackground }

    /// Sessions saved before background agents were tracked have no `isBackground`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        lastSeen = try c.decode(Date.self, forKey: .lastSeen)
        isBackground = try c.decodeIfPresent(Bool.self, forKey: .isBackground) ?? false
    }
}

extension SessionStore {
    /// Takes a status line report (POST /status, see SessionUsage.swift). Only for sessions the hooks
    /// already told us about: the status line alone doesn't say where a session runs, and a report
    /// must not revive one that just ended. It doesn't count as activity: the session's state, and
    /// when it last changed, stay as they are.
    func applyStatus(_ update: StatusUpdate) {
        guard update.isValid, let old = sessions[update.sessionId] else { return }
        // The usage windows belong to the account, not the session: the newest report of each wins.
        var limits = rateLimits
        if let window = update.fiveHour { limits.fiveHour = window }
        if let window = update.sevenDay { limits.sevenDay = window }
        if limits != rateLimits { rateLimits = limits }
        var session = old
        if let percent = update.contextPercent { session.contextPercent = percent }
        if let cost = update.costUSD { session.costUSD = cost }
        guard session.contextPercent != old.contextPercent || session.costUSD != old.costUSD else { return }
        sessions[update.sessionId] = session
    }
}
