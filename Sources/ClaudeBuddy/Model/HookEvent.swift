import Foundation

/// The subset of a Claude Code hook payload the buddy cares about.
struct HookEvent: Decodable {
    let hookEventName: String
    let sessionId: String
    let cwd: String?
    let notificationType: String?
    let message: String?
    let toolName: String?
    /// Set on SubagentStart/SubagentStop, and on any hook that fires inside a subagent.
    let agentId: String?
    /// The subagent's name, e.g. "Explore" or "general-purpose".
    let agentType: String?
    /// SessionStart: "startup", "resume", "clear", "compact" or "fork".
    var source: String? = nil
    /// The git branch checked out in cwd, read by the hook from .git/HEAD. Validated by `SessionStore`.
    var gitBranch: String? = nil
    /// "job" for a command run with buddy-run (see `SessionStore.Job`); nil for Claude Code.
    var kind: String? = nil
    /// A job's name: its program, and maybe a subcommand ("make test"). Sanitized by `SessionStore`.
    var command: String? = nil
    /// How a job's command exited, on its Stop or StopFailure.
    var exitCode: Int? = nil

    /// Which terminal (and tab) the session runs in, from the hook's X-… headers. Not in the JSON body.
    var terminal: TerminalInfo? = nil

    // Short fields the hook derives from the payload (see SessionSignals.swift); validated there.
    /// PreToolUse/PostToolUse/PostToolUseFailure: which tool call, e.g. "toolu_01ABC…".
    var toolUseId: String? = nil
    /// StopFailure: the error type, e.g. "rate_limit", "overloaded", "server_error".
    var error: String? = nil
    /// StopFailure: when a usage limit resets, as Claude Code wrote it: "3:45pm", "Mon 12:00am".
    var limitResets: String? = nil
    /// PostToolUse for TodoWrite: how many todos are completed, and how many there are. Counted by
    /// the hook; the todos themselves never leave it.
    var todoDone: Int? = nil
    var todoTotal: Int? = nil
    /// TaskCreated/TaskCompleted: which task (the TaskCreate/TaskUpdate tools' list), e.g. "1". The task's
    /// subject and description never leave the hook.
    var taskId: String? = nil

    enum CodingKeys: String, CodingKey {
        case toolUseId = "tool_use_id"
        case error
        case limitResets = "limit_resets"
        case todoDone = "todo_done"
        case todoTotal = "todo_total"
        case taskId = "task_id"
        case hookEventName = "hook_event_name"
        case sessionId = "session_id"
        case cwd
        case notificationType = "notification_type"
        case message
        case toolName = "tool_name"
        case agentId = "agent_id"
        case agentType = "agent_type"
        case source
        case gitBranch = "git_branch"
        case kind, command
        case exitCode = "exit_code"
    }

    /// "Claude is waiting for your input" — fired ~60s after a Stop that nobody answered.
    var isIdlePrompt: Bool {
        notificationType == "idle_prompt" || (message?.localizedCaseInsensitiveContains("waiting for your input") ?? false)
    }

    /// Notifications that only report something (a login worked, a question was answered, a usage
    /// limit lifted by itself): nothing is waiting on you.
    var isInformational: Bool {
        ["auth_success", "elicitation_complete", "elicitation_response", "quota_auto_resume_fired"]
            .contains(notificationType ?? "")
    }
}

/// Where a Claude Code session runs, as reported by the hook in request headers. Every field is
/// optional (old hooks send only X-ITerm-Session-Id) and validated here, because some of them end
/// up in AppleScript source or a process's arguments.
struct TerminalInfo: Equatable, Codable {
    /// iTerm2's per-session unique ID (the part of ITERM_SESSION_ID after the colon).
    var itermSessionId: String?
    /// $TERM_PROGRAM, e.g. "iTerm.app", "Apple_Terminal", "vscode", "WezTerm", "ghostty", "tmux".
    var termProgram: String?
    /// $__CFBundleIdentifier: the app the terminal was launched from (set by macOS LaunchServices).
    var bundleId: String?
    /// The controlling terminal of the claude process, e.g. "/dev/ttys004".
    var tty: String?
    /// $WEZTERM_PANE: WezTerm's numeric pane ID.
    var weztermPane: String?
    /// $CMUX_SURFACE_ID: the UUID of cmux's terminal panel, the `id` of a `terminal` in its AppleScript dictionary.
    var cmuxSurfaceId: String?

    /// Builds the info from request headers (names lowercased). Nil when the hook sent nothing usable.
    init?(headers: [String: String]) {
        itermSessionId = Self.itermUniqueId(from: headers["x-iterm-session-id"])
        termProgram = Self.valid(headers["x-term-program"], Self.termProgramPattern)
        bundleId = Self.valid(headers["x-terminal-bundle-id"], Self.bundleIdPattern)
        tty = Self.valid(headers["x-tty"], Self.ttyPattern)
        weztermPane = Self.valid(headers["x-wezterm-pane"], Self.weztermPanePattern)
        cmuxSurfaceId = Self.valid(headers["x-cmux-surface-id"], Self.cmuxSurfacePattern)
        if self == TerminalInfo() { return nil }
    }

    init(itermSessionId: String? = nil, termProgram: String? = nil, bundleId: String? = nil,
         tty: String? = nil, weztermPane: String? = nil, cmuxSurfaceId: String? = nil) {
        self.itermSessionId = itermSessionId
        self.termProgram = termProgram
        self.bundleId = bundleId
        self.tty = tty
        self.weztermPane = weztermPane
        self.cmuxSurfaceId = cmuxSurfaceId
    }

    /// ITERM_SESSION_ID looks like "w0t1p0:6C3B…"; only the part after the colon is stable.
    static func itermUniqueId(from raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let id = raw.split(separator: ":", maxSplits: 1).last.map(String.init) ?? raw
        return valid(id, itermIdPattern)
    }

    static let itermIdPattern = "^[A-Za-z0-9-]{1,64}$"
    static let termProgramPattern = "^[A-Za-z0-9._-]{1,64}$"
    static let bundleIdPattern = "^[A-Za-z0-9.-]{1,128}$"
    static let ttyPattern = "^/dev/ttys[0-9]{1,4}$"
    static let weztermPanePattern = "^[0-9]{1,9}$"
    static let cmuxSurfacePattern = "^[A-Fa-f0-9]{8}(-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}$"

    /// True when the pattern matches the whole value. Checking for any match isn't enough: depending
    /// on the Foundation version, `$` also matches before a trailing newline ("/dev/ttys004\n").
    static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex
    }

    private static func valid(_ value: String?, _ pattern: String) -> String? {
        guard let value, matches(value, pattern) else { return nil }
        return value
    }
}
