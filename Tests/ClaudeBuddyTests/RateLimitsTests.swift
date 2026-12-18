import Foundation
import Testing
@testable import ClaudeBuddy

/// The account's 5-hour and weekly usage windows: parsing the bridge's report, the store, what's shown,
/// and the once-per-period warning.
@MainActor
struct RateLimitsTests {
    let store = SessionStore()
    let now = Date(timeIntervalSince1970: 1_766_000_000)

    func decode(_ body: String) -> StatusUpdate? {
        try? JSONDecoder().decode(StatusUpdate.self, from: Data(body.utf8))
    }

    func window(_ percent: Double, resetsIn seconds: TimeInterval? = 3600) -> RateLimitWindow {
        RateLimitWindow(percent: percent, resetsAt: seconds.map { now.addingTimeInterval($0) })
    }

    /// A Calendar in a fixed zone, so reset times read the same everywhere.
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    // MARK: Parsing

    @Test func decodesTheWindows() throws {
        let update = try #require(decode(#"""
        {"session_id":"s1","context_percent":10,"five_hour_percent":72.5,"five_hour_resets_at":1766003600,
         "seven_day_percent":31,"seven_day_resets_at":1766500000}
        """#))
        #expect(update.fiveHour == RateLimitWindow(percent: 72.5, resetsAt: Date(timeIntervalSince1970: 1_766_003_600)))
        #expect(update.sevenDay == RateLimitWindow(percent: 31, resetsAt: Date(timeIntervalSince1970: 1_766_500_000)))
        // An older bridge sends neither.
        let old = try #require(decode(#"{"session_id":"s1","context_percent":10}"#))
        #expect(old.fiveHour == nil && old.sevenDay == nil)
    }

    @Test func dropsWhatCantBeAWindow() throws {
        // No share, no window; a bad reset time costs only the reset time.
        let update = try #require(decode(#"""
        {"session_id":"s1","five_hour_resets_at":1766003600,"seven_day_percent":40,"seven_day_resets_at":12}
        """#))
        #expect(update.fiveHour == nil)
        #expect(update.sevenDay == RateLimitWindow(percent: 40, resetsAt: nil))
        #expect(decode(#"{"session_id":"s1","five_hour_percent":-5}"#)?.fiveHour == nil)
        #expect(decode(#"{"session_id":"s1","five_hour_percent":"72"}"#)?.fiveHour == nil)
        #expect(decode(#"{"session_id":"s1","five_hour_percent":130}"#)?.fiveHour?.percent == 100)
        #expect(decode(#"{"session_id":"s1","seven_day_percent":5,"seven_day_resets_at":99999999999}"#)?.sevenDay?.resetsAt == nil)
    }

    // MARK: Store

    @Test func windowsAreAccountWideAndNewestWins() {
        store.apply(event("SessionStart", "a"))
        store.apply(event("SessionStart", "b"))
        store.applyStatus(StatusUpdate(sessionId: "a", fiveHour: window(50), sevenDay: window(10, resetsIn: 86_400)))
        #expect(store.rateLimits.fiveHour?.percent == 50)
        // Another session's newer report replaces it; one without a window leaves it alone.
        store.applyStatus(StatusUpdate(sessionId: "b", fiveHour: window(55)))
        store.applyStatus(StatusUpdate(sessionId: "a", contextPercent: 20))
        #expect(store.rateLimits.fiveHour?.percent == 55)
        #expect(store.rateLimits.sevenDay?.percent == 10)
    }

    @Test func aReportNeedsAKnownSession() {
        store.applyStatus(StatusUpdate(sessionId: "ghost", fiveHour: window(99)))
        #expect(store.rateLimits.isEmpty)
    }

    @Test func limitsChangeEvenWhenTheSessionsNumbersDont() {
        store.apply(event("SessionStart", "a"))
        store.applyStatus(StatusUpdate(sessionId: "a", contextPercent: 40, costUSD: 1, fiveHour: window(10)))
        store.applyStatus(StatusUpdate(sessionId: "a", contextPercent: 40, costUSD: 1, fiveHour: window(11)))
        #expect(store.rateLimits.fiveHour?.percent == 11)
        #expect(store.sessions["a"]?.contextPercent == 40)
    }

    @Test func aWindowThatHasResetIsUnknownAgain() {
        let limits = RateLimits(fiveHour: window(80, resetsIn: -1), sevenDay: window(30, resetsIn: 86_400))
        #expect(limits.current(now: now).fiveHour == nil)
        #expect(limits.current(now: now).sevenDay?.percent == 30)
        #expect(limits.label(now: now) == "7d 30%")
        // No reset time: kept until the next report.
        #expect(RateLimits(fiveHour: window(80, resetsIn: nil)).current(now: now).fiveHour?.percent == 80)
    }

    // MARK: What's shown

    @Test func labelsAndDetails() {
        let limits = RateLimits(fiveHour: window(72.4, resetsIn: 3600), sevenDay: window(30.6, resetsIn: 3 * 86_400))
        #expect(limits.label(now: now) == "5h 72% · 7d 31%")
        #expect(limits.label(now: now, windows: [.fiveHour]) == "5h 72%")
        #expect(limits.highest(now: now) == 72.4)
        #expect(RateLimits().label(now: now) == nil)
        #expect(RateLimits().details(now: now) == nil)
        let details = limits.details(now: now, calendar: calendar)
        #expect(details?.contains("5-hour limit: 72% used, resets ") == true)
        #expect(details?.contains("Weekly limit: 31% used, resets ") == true)
    }

    @Test func resetTimesReadLikeClaudeCodesOwn() {
        // 1_766_000_000 is 2025-12-17 19:33:20 UTC.
        #expect(RateLimits.clock(now.addingTimeInterval(1 * 3600), now: now, calendar: calendar) == "8:33pm")
        #expect(RateLimits.clock(Date(timeIntervalSince1970: 1_766_012_400), now: now, calendar: calendar) == "11pm")
        // Another day carries the weekday, and the minutes ("Mon 12:00am" is how Claude Code words a weekly reset).
        #expect(RateLimits.clock(Date(timeIntervalSince1970: 1_766_016_000), now: now, calendar: calendar) == "Thu 12:00am")
    }

    // MARK: State JSON

    @Test func stateJSONCarriesTheCurrentWindows() throws {
        func rateLimits() throws -> Any? {
            let state = try #require(JSONSerialization.jsonObject(with: store.stateJSON(buddy: nil, now: now)) as? [String: Any])
            return state["rate_limits"]
        }
        #expect(try rateLimits() is NSNull)
        store.apply(event("SessionStart", "a"))
        store.applyStatus(StatusUpdate(sessionId: "a", fiveHour: window(72.5, resetsIn: 3600), sevenDay: window(31, resetsIn: -5)))
        let json = try #require(try rateLimits() as? [String: Any])
        // The weekly window has reset since it was reported, so it's left out.
        #expect(json.keys.sorted() == ["five_hour"])
        let five = try #require(json["five_hour"] as? [String: Any])
        #expect(five["percent"] as? Double == 72.5)
        #expect(five["resets_at"] as? String == "2025-12-17T20:33:20Z")
    }

    // MARK: Warnings

    @Test func warnsOncePerWindowAndPeriod() {
        var warnings = RateLimitWarnings()
        let low = RateLimits(fiveHour: window(60), sevenDay: window(95, resetsIn: 86_400))
        // Only the weekly window is past 90%.
        let first = warnings.check(low, now: now)
        #expect(first == [.init(window: .sevenDay, percent: 95, resetsAt: now.addingTimeInterval(86_400))])
        #expect(first.first?.title == "Weekly limit: 95% used")
        #expect(warnings.check(low, now: now).isEmpty)
        // Climbing to 91%, and past 90 again with new numbers, is still the same period.
        let climbing = RateLimits(fiveHour: window(91), sevenDay: window(97, resetsIn: 86_400))
        #expect(warnings.check(climbing, now: now) == [.init(window: .fiveHour, percent: 91, resetsAt: now.addingTimeInterval(3600))])
        #expect(warnings.check(RateLimits(fiveHour: window(99), sevenDay: window(98, resetsIn: 86_400)), now: now).isEmpty)
    }

    @Test func warnsAgainInTheNextPeriod() {
        var warnings = RateLimitWarnings()
        #expect(warnings.check(RateLimits(fiveHour: window(92)), now: now).count == 1)
        // The window reset (a new reset time), and used up again.
        let later = now.addingTimeInterval(6 * 3600)
        let next = RateLimits(fiveHour: RateLimitWindow(percent: 93, resetsAt: later.addingTimeInterval(5 * 3600)))
        #expect(warnings.check(next, now: later).count == 1)
    }

    @Test func dropsBelowTheRearmLevelToWarnAgain() {
        var warnings = RateLimitWarnings()
        #expect(warnings.check(RateLimits(fiveHour: window(92, resetsIn: nil)), now: now).count == 1)
        #expect(warnings.check(RateLimits(fiveHour: window(85, resetsIn: nil)), now: now).isEmpty)   // between: stays quiet
        #expect(warnings.check(RateLimits(fiveHour: window(92, resetsIn: nil)), now: now).isEmpty)   // …and isn't a new period
        #expect(warnings.check(RateLimits(fiveHour: window(10, resetsIn: nil)), now: now).isEmpty)
        #expect(warnings.check(RateLimits(fiveHour: window(92, resetsIn: nil)), now: now).count == 1)
    }

    @Test func aWindowThatHasResetDoesNotWarn() {
        var warnings = RateLimitWarnings()
        #expect(warnings.check(RateLimits(fiveHour: window(97, resetsIn: -10)), now: now).isEmpty)
    }
}
