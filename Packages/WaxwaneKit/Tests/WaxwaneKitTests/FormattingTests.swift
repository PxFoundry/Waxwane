import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct FormattingTests {
    let now = Date(timeIntervalSince1970: 1_796_472_960) // 2026-12-05T12:16:00Z
    let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    var formatter: UsageFormatter { UsageFormatter(calendar: calendar, locale: Locale(identifier: "en_US")) }

    func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    @Test func nowIsExpectedInstant() {
        #expect(now == utc("2026-12-05T12:16:00Z"))
    }

    @Test func countdownFormats() {
        let f = formatter
        #expect(f.countdown(to: now.addingTimeInterval(2 * 3600 + 14 * 60), now: now) == "2h 14m")
        #expect(f.countdown(to: now.addingTimeInterval(4 * 3600 + 6 * 60), now: now) == "4h 06m")
        #expect(f.countdown(to: now.addingTimeInterval(3 * 86400 + 6 * 3600), now: now) == "3d 6h")
        #expect(f.countdown(to: now.addingTimeInterval(42 * 60), now: now) == "42m")
        #expect(f.countdown(to: now.addingTimeInterval(-60), now: now) == nil)
    }

    @Test func countdownUnderAMinute() {
        #expect(formatter.countdown(to: now.addingTimeInterval(30), now: now) == "<1m")
        #expect(formatter.countdown(to: now.addingTimeInterval(59.9), now: now) == "<1m")
        #expect(formatter.countdown(to: now.addingTimeInterval(60), now: now) == "1m")
    }

    @Test func percentSurvivesNonFiniteAndHugeValues() {
        let f = formatter
        #expect(f.percent(37.6) == "38%")
        #expect(f.percent(.nan) == UsageFormatter.missingValue)
        #expect(f.percent(.infinity) == UsageFormatter.missingValue)
        #expect(f.percent(-.infinity) == UsageFormatter.missingValue)
        #expect(f.percent(1e30) == "999999%")
        #expect(f.percent(-5) == "0%")
    }

    @Test func shortDate() {
        #expect(formatter.shortDate(utc("2026-12-12T09:00:00Z"), now: now) == "Dec 12")
        #expect(formatter.shortDate(utc("2027-01-03T09:00:00Z"), now: now) == "Jan 3, 2027")
    }

    @Test func absoluteFormats() {
        let f = formatter
        #expect(f.absolute(utc("2026-12-05T15:30:00Z"), now: now) == "Today at 3:30 PM")
        #expect(f.absolute(utc("2026-12-06T09:00:00Z"), now: now) == "Tomorrow at 9:00 AM")
        #expect(f.absolute(utc("2026-12-07T09:00:00Z"), now: now) == "Mon 9:00 AM")
    }

    @Test func absoluteUsesCalendarTimeZone() {
        var tokyo = calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let f = UsageFormatter(calendar: tokyo, locale: Locale(identifier: "en_US"))
        // 15:30Z is 00:30 on Dec 6 in Tokyo; now (21:16 Dec 5 Tokyo) makes that tomorrow.
        #expect(f.absolute(utc("2026-12-05T15:30:00Z"), now: now) == "Tomorrow at 12:30 AM")
    }

    @Test func percentRounds() {
        #expect(formatter.percent(37.6) == "38%")
        #expect(formatter.percent(0) == "0%")
    }

    @Test func passedFiveHourAwaitsRefresh() {
        let w = UsageWindow(kind: .fiveHour, usedPercent: 80, resetsAt: now.addingTimeInterval(-60))
        let e = EffectiveWindow.make(w, now: now)
        #expect(e.usedPercent == 0)
        #expect(e.resetsAt == nil)
        #expect(e.isAwaitingRefresh)
    }

    @Test func passedWeeklyRollsForward() {
        let old = now.addingTimeInterval(-8 * 86400)
        let e = EffectiveWindow.make(UsageWindow(kind: .weekly, usedPercent: 50, resetsAt: old), now: now)
        #expect(e.resetsAt == old.addingTimeInterval(14 * 86400))
        #expect(e.usedPercent == 0)
        #expect(e.isAwaitingRefresh)
        let s = EffectiveWindow.make(UsageWindow(kind: .scoped(name: "X"), usedPercent: 9, resetsAt: old), now: now)
        #expect(s.resetsAt == old.addingTimeInterval(14 * 86400))
    }

    @Test func futureWindowUnchanged() {
        let reset = now.addingTimeInterval(3600)
        let e = EffectiveWindow.make(UsageWindow(kind: .fiveHour, usedPercent: 40, resetsAt: reset), now: now)
        #expect(e == EffectiveWindow(usedPercent: 40, resetsAt: reset, isAwaitingRefresh: false))
        let n = EffectiveWindow.make(UsageWindow(kind: .weekly, usedPercent: 5, resetsAt: nil), now: now)
        #expect(n == EffectiveWindow(usedPercent: 5, resetsAt: nil, isAwaitingRefresh: false))
    }

    @Test func remainingMode() {
        #expect(DisplayMode.remaining.value(38) == 62)
        #expect(DisplayMode.remaining.value(130) == 0)
        #expect(DisplayMode.used.value(38) == 38)
    }

    /// The menu bar's minute tick lands as the minute changes, not 60 seconds after launch.
    @Test func minuteBoundaryIsTheStartOfTheNextMinute() {
        #expect(MinuteBoundary.interval(after: utc("2026-12-05T12:16:30Z")) == 30)
        #expect(MinuteBoundary.interval(after: utc("2026-12-05T12:16:59Z")) == 1)
        #expect(MinuteBoundary.interval(after: now) == 60)
        #expect(abs(MinuteBoundary.interval(after: now.addingTimeInterval(0.25)) - 59.75) < 0.0001)
        // Before the reference date too.
        #expect(MinuteBoundary.interval(after: utc("1999-12-31T23:59:45Z")) == 15)
    }
}
