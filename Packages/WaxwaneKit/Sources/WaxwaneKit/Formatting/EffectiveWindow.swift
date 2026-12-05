import Foundation

/// A usage window as it should be displayed at a given instant, accounting
/// for resets that have already passed but have not been re-fetched yet.
public struct EffectiveWindow: Sendable, Equatable {
    public var usedPercent: Double?
    public var resetsAt: Date?
    public var isAwaitingRefresh: Bool

    public init(usedPercent: Double?, resetsAt: Date?, isAwaitingRefresh: Bool) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.isAwaitingRefresh = isAwaitingRefresh
    }

    static let weeklyPeriod: TimeInterval = 7 * 24 * 60 * 60

    public static func make(_ w: UsageWindow, now: Date) -> EffectiveWindow {
        guard let resetsAt = w.resetsAt, resetsAt <= now else {
            return EffectiveWindow(usedPercent: w.usedPercent, resetsAt: w.resetsAt, isAwaitingRefresh: false)
        }
        switch w.kind {
        case .fiveHour:
            return EffectiveWindow(usedPercent: 0, resetsAt: nil, isAwaitingRefresh: true)
        case .weekly, .scoped:
            let periods = (now.timeIntervalSince(resetsAt) / weeklyPeriod).rounded(.down) + 1
            let next = resetsAt.addingTimeInterval(periods * weeklyPeriod)
            return EffectiveWindow(usedPercent: 0, resetsAt: next, isAwaitingRefresh: true)
        }
    }
}
