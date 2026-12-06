import Foundation

public enum DisplayMode: String, Codable, Sendable, CaseIterable {
    case used, remaining

    public func value(_ usedPercent: Double) -> Double {
        switch self {
        case .used: usedPercent
        case .remaining: max(0, 100 - usedPercent)
        }
    }
}

public struct UsageFormatter: Sendable {
    /// Shown for a value there's no reading for.
    public static let missingValue = "—"

    public var calendar: Calendar
    public var locale: Locale

    public init(calendar: Calendar, locale: Locale) {
        self.calendar = calendar
        self.locale = locale
    }

    public func countdown(to: Date, now: Date) -> String? {
        let seconds = to.timeIntervalSince(now)
        guard seconds > 0 else { return nil }
        if seconds < 60 { return "<1m" }
        let totalMinutes = Int(seconds / 60)
        let days = totalMinutes / 1440
        let hours = (totalMinutes % 1440) / 60
        let minutes = totalMinutes % 60
        if days >= 1 { return "\(days)d \(hours)h" }
        if hours >= 1 { return "\(hours)h " + (minutes < 10 ? "0" : "") + "\(minutes)m" }
        return "\(minutes)m"
    }

    public func absolute(_ date: Date, now: Date) -> String {
        // ICU emits a narrow no-break space before AM/PM; normalize to a plain space.
        let time = date.formatted(timeStyle(Date.FormatStyle().hour().minute()))
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        if calendar.isDate(date, inSameDayAs: now) { return "Today at \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow at \(time)"
        }
        let weekday = date.formatted(timeStyle(Date.FormatStyle().weekday(.abbreviated)))
        return "\(weekday) \(time)"
    }

    /// A whole-number percentage; `missingValue` for a value that isn't a number, and out-of-range values are clamped.
    public func percent(_ v: Double) -> String {
        guard v.isFinite else { return Self.missingValue }
        return "\(Int(min(max(v, 0), 999_999).rounded()))%"
    }

    /// "Dec 12", with the year when it isn't the current one: "Jan 3, 2027".
    public func shortDate(_ date: Date, now: Date) -> String {
        var style = Date.FormatStyle().month(.abbreviated).day()
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
        return date.formatted(timeStyle(style))
    }

    private func timeStyle(_ base: Date.FormatStyle) -> Date.FormatStyle {
        var style = base
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        style.locale = locale
        return style
    }
}
