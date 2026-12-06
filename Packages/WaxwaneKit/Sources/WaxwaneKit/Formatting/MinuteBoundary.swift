import Foundation

/// When a once-a-minute tick should next fire, so it lands as the minute changes.
public enum MinuteBoundary {
    /// The time from `date` until the next minute starts: 60 seconds when `date` starts a minute.
    public static func interval(after date: Date) -> TimeInterval {
        // The reference date starts a minute; leap seconds aside, so does every 60 seconds from it.
        let intoMinute = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
        return 60 - (intoMinute < 0 ? intoMinute + 60 : intoMinute)
    }
}
