import Foundation

// Richer signals the hook derives from the payload, kept per session: a usage limit the session
// is resting on, the tool calls running right now, and the todo or task list's progress. All of them
// are short validated values or counts; the text they come from never leaves the hook.

/// A usage limit a session stopped on (StopFailure with error "rate_limit"). Unlike other errors,
/// there's nothing to do but wait, so the session rests (idle, with a quiet "Limit · back at 3:45pm"
/// bubble) instead of shouting *Oops!*.
struct UsageLimit: Codable, Equatable {
    /// When the limit resets, as Claude Code wrote it: "3:45pm" or "Mon 12:00am" (validated).
    var resets: String?
    let since: Date

    /// "3:45pm", "12am", "Mon 12:00am": what the hook may send (it matches the same thing).
    nonisolated static let resetsPattern = "^((Mon|Tue|Wed|Thu|Fri|Sat|Sun) )?[0-9]{1,2}(:[0-9]{2})?[ap]m$"

    nonisolated static func validResets(_ raw: String?) -> String? {
        guard let raw, TerminalInfo.matches(raw, resetsPattern) else { return nil }
        return raw
    }

    /// `resets` as a date: its first occurrence after `since`, in the local time zone. Nil when
    /// there's no reset time, or it doesn't read as one ("13pm").
    func resetsAt(calendar: Calendar = .current) -> Date? {
        guard let resets else { return nil }
        var text = Substring(resets)
        var components = DateComponents()
        let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        if let space = text.firstIndex(of: " ") {
            guard let day = weekdays.firstIndex(of: String(text[..<space])) else { return nil }
            components.weekday = day + 1
            text = text[text.index(after: space)...]
        }
        let pm = text.hasSuffix("pm")
        let parts = text.dropLast(2).split(separator: ":")
        guard let hour = parts.first.flatMap({ Int($0) }), (1...12).contains(hour) else { return nil }
        let minute = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        guard minute < 60 else { return nil }
        components.hour = hour % 12 + (pm ? 12 : 0)
        components.minute = minute
        return calendar.nextDate(after: since, matching: components, matchingPolicy: .nextTime)
    }
}

/// A tool call that started (PreToolUse) and hasn't finished yet.
struct RunningTool: Codable, Equatable {
    let name: String
    /// The subagent that runs it; nil for the main agent.
    let agent: String?
    let startedAt: Date
}

/// How far the session's todo list (TodoWrite) or task list (TaskCreate/TaskUpdate) has got: `done` of
/// `total` completed.
struct TodoProgress: Codable, Equatable {
    let done: Int
    let total: Int

    var isComplete: Bool { done >= total }
}

extension SessionStore {
    /// A tool running this long gets named in the list: "Running Bash · 6m".
    nonisolated static let longToolAfter: TimeInterval = 30
    /// ...and this long, an hourglass.
    nonisolated static let veryLongToolAfter: TimeInterval = 5 * 60
    /// More running tool calls than this for one session means their ends got lost; start over.
    nonisolated static let maxRunningTools = 32
    nonisolated static let maxTodos = 999
}

extension SessionStore.Session {
    var isLimited: Bool { limit != nil }

    /// Handles what the signals change, before `SessionStore.apply` does the rest. Returns true when
    /// the event is fully handled here (a usage limit starting, or anything while resting on one).
    ///
    /// While a session rests on a limit, only what shows it's going again (a prompt, the limit lifting
    /// by itself, a permission prompt, the turn ending) or needs you wakes it: a late tool or subagent
    /// event from before the limit is ignored, the way PostToolUse never overrides Stop.
    mutating func applySignals(_ event: HookEvent, now: Date) -> Bool {
        let name = event.hookEventName
        if name == "StopFailure", event.error == "rate_limit" {
            rest(UsageLimit(resets: UsageLimit.validResets(event.limitResets), since: now), now: now)
            return true
        }
        if isLimited {
            switch (name, event.notificationType) {
            case ("Notification", "quota_auto_resume_fired"):
                // Claude Code continues the task on its own.
                limit = nil
                state = .working
                resumeState = .idle
                turnStartedAt = now
                changedAt = now
                return true
            case ("Notification", "idle_prompt"), ("Notification", "quota_auto_resume_disabled"):
                // Still limited: no wait, or the wait ended without continuing.
                return true
            case ("Notification", _) where event.isInformational:
                return true
            case ("UserPromptSubmit", _), ("PermissionRequest", _), ("Stop", _), ("StopFailure", _), ("Notification", _):
                limit = nil
            case ("SessionStart", _) where event.source == "resume" || event.source == "clear":
                limit = nil
            default:
                return true
            }
        }

        switch name {
        case "UserPromptSubmit" where state != .working:
            // A new turn: the last one's tools are over, and a finished todo list is done with.
            tools = nil
            if todo?.isComplete == true {
                todo = nil
                tasks = nil
            }
        case "SessionStart" where event.source == "resume" || event.source == "clear":
            tools = nil
            todo = nil
            tasks = nil
        case "TaskCreated", "TaskCompleted":
            countTask(event)
        case "PreToolUse":
            // Only while a turn is on (a permission prompt's tool starts before it's asked about).
            guard state == .working || isPermissionPrompt, let tool = event.toolName else { break }
            var running = tools ?? [:]
            if running.count >= SessionStore.maxRunningTools { running = [:] }
            running[Self.toolKey(event)] = RunningTool(name: tool, agent: event.agentId, startedAt: now)
            tools = running
        case "PostToolUse", "PostToolUseFailure":
            finishTool(event)
            if name == "PostToolUse", event.toolName == "TodoWrite", event.agentId == nil,
               let total = event.todoTotal, let done = event.todoDone {
                todo = (1...SessionStore.maxTodos).contains(total)
                    ? TodoProgress(done: min(max(done, 0), total), total: total) : nil
            }
        case "SubagentStop":
            if let agent = event.agentId { tools = tools?.filter { $0.value.agent != agent } }
        default:
            break
        }
        return false
    }

    /// A task the model made or finished with TaskCreate/TaskUpdate. Newer models keep their plan there
    /// instead of in TodoWrite, and the hook reports each one by id (never its subject), so the list is
    /// counted here: every id seen is a task, and the ones completed are done. A task finished before
    /// the app saw it made (it was launched mid-session) counts as one too. Tasks of subagents and
    /// teammates share the list, so unlike TodoWrite they count whoever made them.
    private mutating func countTask(_ event: HookEvent) {
        guard let id = Self.validTaskId(event.taskId) else { return }
        var list = tasks ?? [:]
        guard list[id] != nil || list.count < SessionStore.maxTodos else { return }
        if event.hookEventName == "TaskCompleted" {
            list[id] = true
        } else if list[id] == nil {
            list[id] = false   // a repeated TaskCreated doesn't reopen a finished task
        }
        tasks = list
        todo = TodoProgress(done: list.values.filter { $0 }.count, total: list.count)
    }

    nonisolated static func validTaskId(_ raw: String?) -> String? {
        guard let raw, TerminalInfo.matches(raw, "^[A-Za-z0-9_-]{1,64}$") else { return nil }
        return raw
    }

    /// After `SessionStore.apply`: tool calls only run while a turn is on.
    mutating func settleSignals() {
        if !(state == .working || isPermissionPrompt) { tools = nil }
        if tools?.isEmpty == true { tools = nil }
    }

    /// Rests on a usage limit: idle, nothing pending, no subagents or tools (the turn is over).
    private mutating func rest(_ limit: UsageLimit, now: Date) {
        self.limit = limit
        state = .idle
        isError = false
        resumeState = .idle
        pendingTool = nil
        pendingAgent = nil
        waitingMessage = nil
        turnStartedAt = nil
        agents = [:]
        tools = nil
        changedAt = now
    }

    /// The tool call an event is about: by tool_use_id, or (from an older hook) by agent and tool.
    private static func toolKey(_ event: HookEvent) -> String {
        if let id = event.toolUseId, TerminalInfo.matches(id, "^[A-Za-z0-9_-]{1,64}$") { return id }
        return "\(event.agentId ?? "")|\(event.toolName ?? "")"
    }

    private mutating func finishTool(_ event: HookEvent) {
        guard var running = tools else { return }
        if running.removeValue(forKey: Self.toolKey(event)) == nil,
           let oldest = running.filter({ $0.value.agent == event.agentId && $0.value.name == event.toolName })
            .min(by: { $0.value.startedAt < $1.value.startedAt }) {
            // An id we never saw start: the same tool from the same agent, oldest first.
            running[oldest.key] = nil
        }
        tools = running
    }

    /// The main agent's longest-running tool call, while the session works.
    var currentTool: RunningTool? {
        guard state == .working else { return nil }
        return tools?.values.filter { $0.agent == nil }.min { $0.startedAt < $1.startedAt }
    }

    /// The current tool once it has run for `SessionStore.longToolAfter`, and for how long.
    func longTool(now: Date = Date()) -> (name: String, elapsed: TimeInterval)? {
        guard let tool = currentTool else { return nil }
        let elapsed = now.timeIntervalSince(tool.startedAt)
        guard elapsed >= SessionStore.longToolAfter else { return nil }
        let name = tool.name.hasPrefix("mcp__") ? tool.name.components(separatedBy: "__").last ?? tool.name : tool.name
        return SessionStore.sanitized(name, maxLength: 24).map { ($0, elapsed) }
    }

    func isToolLongRunning(now: Date = Date()) -> Bool {
        (longTool(now: now)?.elapsed ?? 0) >= SessionStore.veryLongToolAfter
    }

    /// Kept past the usual 3 hours of quiet while it waits for a known reset time.
    func isRestingUntilReset(now: Date) -> Bool {
        (limit?.resetsAt()).map { $0 > now } ?? false
    }

    /// The limit's reset time has passed. When Claude Code doesn't continue by itself, nothing else
    /// says so, so `removeStale` lifts it then.
    func limitHasLifted(now: Date) -> Bool {
        (limit?.resetsAt()).map { $0 <= now } ?? false
    }
}

extension SessionStore {
    /// Extra fields for each session in `GET /state` (none change on every event).
    nonisolated static func signalFields(_ s: Session) -> [String: Any] {
        [
            "limited": s.isLimited,
            "limit_resets": s.limit?.resets ?? NSNull(),
            "todo_done": s.todo?.done ?? NSNull(),
            "todo_total": s.todo?.total ?? NSNull(),
        ]
    }

    /// Extra fields for each session in `GET /sessions`: those, and the running tool.
    nonisolated static func signalDebugFields(_ s: Session) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        return signalFields(s).merging([
            "tool": s.currentTool?.name ?? NSNull(),
            "tool_since": s.currentTool.map { formatter.string(from: $0.startedAt) } ?? NSNull(),
            "running_tools": s.tools?.count ?? 0,
        ]) { $1 }
    }
}
