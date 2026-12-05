import Foundation

/// The Orbit panel footer: data age, the display-mode toggle label and the update badge.
public struct FooterModel: Equatable, Sendable {
    public var updatedText: String
    public var displayLabel: String
    public var updateBadge: String?
    public var isStale: Bool

    public init(updatedText: String, displayLabel: String, updateBadge: String?, isStale: Bool) {
        self.updatedText = updatedText
        self.displayLabel = displayLabel
        self.updateBadge = updateBadge
        self.isStale = isStale
    }

    /// A reading never counts as stale before this age, however short the refresh interval.
    static let minimumStaleAge: TimeInterval = 15 * 60

    public static func make(
        lastLiveUpdate: Date?,
        isCached: Bool,
        interval: RefreshInterval,
        display: DisplayMode,
        updateAvailable: String?,
        now: Date
    ) -> FooterModel {
        var updatedText = isCached ? "Showing saved data" : ""
        var isStale = false
        if let lastLiveUpdate {
            let age = now.timeIntervalSince(lastLiveUpdate)
            isStale = age > max(3 * TimeInterval(interval.rawValue), minimumStaleAge)
            updatedText = "Updated " + ago(age) + (isStale ? " · stale" : "")
        }
        return FooterModel(
            updatedText: updatedText,
            displayLabel: display == .used ? "Display: Used" : "Display: Remaining",
            updateBadge: updateAvailable == nil ? nil : "Update available",
            isStale: isStale)
    }

    private static func ago(_ age: TimeInterval) -> String {
        let minutes = Int(age / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        if minutes < 24 * 60 { return "\(minutes / 60)h ago" }
        return "\(minutes / (24 * 60))d ago"
    }
}
