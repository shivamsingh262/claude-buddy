import Foundation

/// How much of one of Claude Code's usage windows is spent: the `rate_limits` the status line gets on
/// Pro and Max plans (the 5-hour window and the weekly one). Unlike context and cost they belong to
/// the account, not a session, so the store keeps the newest report of each.
struct RateLimitWindow: Codable, Equatable {
    /// The share used, 0–100.
    var percent: Double
    /// When the window resets and starts over; nil when Claude Code didn't say.
    var resetsAt: Date?

    /// A window that has reset has started over, so its old percentage says nothing now: it counts as
    /// unknown until the next status line report.
    func isCurrent(now: Date) -> Bool { resetsAt.map { $0 > now } ?? true }

    /// A status line number as the bridge sends it, or nil when it can't be a share of a window.
    nonisolated static func valid(percent: Double?, resetsAt: Double?) -> RateLimitWindow? {
        guard let percent, percent.isFinite, percent >= 0 else { return nil }
        var reset: Date?
        // Epoch seconds; anything before 2001 or after 2100 isn't a reset time.
        if let resetsAt, resetsAt.isFinite, resetsAt > 1_000_000_000, resetsAt < 4_102_444_800 {
            reset = Date(timeIntervalSince1970: resetsAt)
        }
        return RateLimitWindow(percent: min(percent, 100), resetsAt: reset)
    }
}

/// The account's usage windows, as last reported.
struct RateLimits: Codable, Equatable {
    enum Window: String, CaseIterable, Codable {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"

        /// "5h", "7d": for the list and the menu.
        var short: String { self == .fiveHour ? "5h" : "7d" }
        /// "5-hour", "Weekly": starts a sentence ("5-hour limit: 91% used").
        var title: String { self == .fiveHour ? "5-hour" : "Weekly" }
    }

    var fiveHour: RateLimitWindow?
    var sevenDay: RateLimitWindow?

    subscript(window: Window) -> RateLimitWindow? {
        get { window == .fiveHour ? fiveHour : sevenDay }
        set { if window == .fiveHour { fiveHour = newValue } else { sevenDay = newValue } }
    }

    /// Only the windows that haven't reset since they were reported.
    func current(now: Date = Date()) -> RateLimits {
        var limits = self
        for window in Window.allCases where !(limits[window]?.isCurrent(now: now) ?? true) { limits[window] = nil }
        return limits
    }

    var isEmpty: Bool { fiveHour == nil && sevenDay == nil }

    /// From this share on, the label turns orange, and red from the second level (like the context gauge).
    nonisolated static let highAt: Double = 80
    nonisolated static let criticalAt: Double = 95

    /// "5h 72% · 7d 31%": whichever windows are known and current; nil when none is.
    func label(now: Date = Date(), windows: [Window] = Window.allCases) -> String? {
        let current = current(now: now)
        let parts = windows.compactMap { window in current[window].map { "\(window.short) \(Int($0.percent.rounded()))%" } }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The highest share among the current windows, to color the label by.
    func highest(now: Date = Date()) -> Double? {
        let current = current(now: now)
        return Window.allCases.compactMap { current[$0]?.percent }.max()
    }

    /// "5-hour window: 72% used, resets 3:45pm" for each current window, one per line (a tooltip).
    func details(now: Date = Date(), calendar: Calendar = .current) -> String? {
        let current = current(now: now)
        let lines = Window.allCases.compactMap { window -> String? in
            guard let w = current[window] else { return nil }
            let reset = w.resetsAt.map { ", resets \(Self.clock($0, now: now, calendar: calendar))" } ?? ""
            return "\(window.title) limit: \(Int(w.percent.rounded()))% used\(reset)"
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// "3:45pm" or "4pm" for a time today, "Mon 12:00am" for another day: how Claude Code words a reset time.
    nonisolated static func clock(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        if calendar.isDate(date, inSameDayAs: now) {
            formatter.dateFormat = calendar.component(.minute, from: date) == 0 ? "ha" : "h:mma"
        } else {
            formatter.dateFormat = "EEE h:mma"
        }
        return formatter.string(from: date).replacingOccurrences(of: "AM", with: "am").replacingOccurrences(of: "PM", with: "pm")
    }
}

/// Tells when a window has just become nearly used up, once per window and period, so the buddy can say
/// so before Claude Code stops (the *Limit · back at 3:45pm* bubble only comes after).
struct RateLimitWarnings {
    struct Warning: Equatable {
        let window: RateLimits.Window
        let percent: Double
        let resetsAt: Date?

        /// "5-hour limit: 91% used"
        var title: String { "\(window.title) limit: \(Int(percent.rounded()))% used" }
    }

    nonisolated static let threshold: Double = 90
    /// A window that drops back under this (it reset) can warn again.
    nonisolated static let rearmBelow: Double = 80

    /// Per window: the reset time it last warned for (`.distantPast` when it has none).
    private var warned: [RateLimits.Window: Date] = [:]

    /// The windows that crossed the threshold since the last call. A window warns once per period (its
    /// reset time says which), and starts over once it has reset or dropped well below.
    mutating func check(_ limits: RateLimits, now: Date = Date()) -> [Warning] {
        var warnings: [Warning] = []
        for window in RateLimits.Window.allCases {
            guard let w = limits[window], w.isCurrent(now: now), w.percent >= Self.rearmBelow else {
                warned[window] = nil
                continue
            }
            let period = w.resetsAt ?? .distantPast
            guard w.percent >= Self.threshold, warned[window] != period else { continue }
            warned[window] = period
            warnings.append(Warning(window: window, percent: w.percent, resetsAt: w.resetsAt))
        }
        return warnings
    }
}
