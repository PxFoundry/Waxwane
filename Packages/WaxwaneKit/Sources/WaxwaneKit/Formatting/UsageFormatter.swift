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
    public var calendar: Calendar
    public var locale: Locale

    public init(calendar: Calendar, locale: Locale) {
        self.calendar = calendar
        self.locale = locale
    }

    public func countdown(to: Date, now: Date) -> String? {
        let seconds = to.timeIntervalSince(now)
        guard seconds > 0 else { return nil }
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

    public func percent(_ v: Double) -> String {
        "\(Int(v.rounded()))%"
    }

    private func timeStyle(_ base: Date.FormatStyle) -> Date.FormatStyle {
        var style = base
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        style.locale = locale
        return style
    }
}
