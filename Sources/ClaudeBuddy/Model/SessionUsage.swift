import Foundation

/// What the status line bridge (hooks/claude-buddy-statusline.sh) reports for a session: how full its
/// context window is, what it has cost so far, and (on Pro and Max plans) how much of the account's
/// 5-hour and weekly usage windows is spent. Sent to `POST /status` whenever they change; numbers
/// only, so nothing about the conversation leaves Claude Code this way.
struct StatusUpdate: Decodable, Equatable {
    let sessionId: String
    /// Claude Code's `context_window.used_percentage`; nil when it isn't known yet.
    var contextPercent: Double?
    /// Claude Code's `cost.total_cost_usd`, an estimate at list price.
    var costUSD: Double?
    /// Claude Code's `rate_limits.five_hour` and `.seven_day`: the account's usage windows. Absent on
    /// plans without them, and before the first reply of a session.
    var fiveHour: RateLimitWindow?
    var sevenDay: RateLimitWindow?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case contextPercent = "context_percent"
        case costUSD = "cost_usd"
        case fiveHourPercent = "five_hour_percent"
        case fiveHourResetsAt = "five_hour_resets_at"
        case sevenDayPercent = "seven_day_percent"
        case sevenDayResetsAt = "seven_day_resets_at"
    }

    init(sessionId: String, contextPercent: Double? = nil, costUSD: Double? = nil,
         fiveHour: RateLimitWindow? = nil, sevenDay: RateLimitWindow? = nil) {
        self.sessionId = sessionId
        self.contextPercent = contextPercent
        self.costUSD = costUSD
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }

    /// Out-of-range numbers (and anything that isn't a number) are dropped, not rejected, so a
    /// future Claude Code reporting something odd can't make the whole update fail.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        contextPercent = (try? c.decodeIfPresent(Double.self, forKey: .contextPercent))
            .flatMap { $0.isFinite && $0 >= 0 ? min($0, 100) : nil }
        costUSD = (try? c.decodeIfPresent(Double.self, forKey: .costUSD))
            .flatMap { $0.isFinite && $0 >= 0 && $0 < 1_000_000 ? $0 : nil }
        fiveHour = RateLimitWindow.valid(percent: try? c.decodeIfPresent(Double.self, forKey: .fiveHourPercent),
                                         resetsAt: try? c.decodeIfPresent(Double.self, forKey: .fiveHourResetsAt))
        sevenDay = RateLimitWindow.valid(percent: try? c.decodeIfPresent(Double.self, forKey: .sevenDayPercent),
                                         resetsAt: try? c.decodeIfPresent(Double.self, forKey: .sevenDayResetsAt))
    }

    /// A session id the store accepts, as for hook events.
    var isValid: Bool { !sessionId.isEmpty && sessionId.count <= 256 }
}

extension SessionStore {
    /// From this much context in use, the buddy shows its "getting full" gauge.
    nonisolated static let contextFullAt: Double = 80
    // applyStatus(_:) is in SessionStore.swift, which alone may change `sessions`.
}

extension SessionStore.Session {
    /// The context window is nearly full, so Claude Code will compact soon.
    var isContextFull: Bool { (contextPercent ?? 0) >= SessionStore.contextFullAt }

    /// Past the soft cost cap (nil when the cap is off).
    func isOverCostCap(_ cap: Double?) -> Bool {
        guard let cap, let costUSD else { return false }
        return costUSD >= cap
    }

    /// "62% context · $1.40", either half alone, or nil before the status line has reported.
    var usageLabel: String? {
        let parts = [contextPercent.map { "\(Int($0.rounded()))% context" }, costUSD.map(Self.dollars)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "$0.42", "$12.30", "$140".
    static func dollars(_ amount: Double) -> String {
        amount >= 100 ? "$\(Int(amount.rounded()))" : String(format: "$%.2f", amount)
    }
}

extension Settings {
    /// The soft cost cap per session in dollars, or nil when it's off.
    var costCap: Double? { Self.costCap(enabled: costCapEnabled, amount: costCapUSD) }

    nonisolated static func costCap(enabled: Bool, amount: Double) -> Double? { enabled && amount > 0 ? amount : nil }
}
