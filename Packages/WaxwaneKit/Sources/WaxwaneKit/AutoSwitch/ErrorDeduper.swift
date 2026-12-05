import Foundation

/// Decides which `cswap auto` errors are worth surfacing, so a repeating error notifies once an hour.
///
/// Messages that differ only in their numbers ("failed 3 times", "failed 4 times") count as the same error.
public struct ErrorDeduper: Sendable {
    public static let window: TimeInterval = 3600

    /// When each error key was last surfaced.
    private var surfacedAt: [String: Date] = [:]

    public init() {}

    /// Returns whether `message` should be shown, and if so remembers it for the next `window` seconds.
    public mutating func shouldSurface(_ message: String, at date: Date) -> Bool {
        surfacedAt = surfacedAt.filter { date.timeIntervalSince($0.value) < Self.window }
        let key = message.replacing(/\d+/, with: "#")
        guard surfacedAt[key] == nil else { return false }
        surfacedAt[key] = date
        return true
    }
}
