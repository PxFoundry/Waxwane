import Foundation

/// The Orbit panel footer: data age, the display-mode toggle label and the update badge.
public struct FooterModel: Equatable, Sendable {
    public var updatedText: String
    public var displayLabel: String
    /// The claude-swap update badge.
    public var updateBadge: String?
    /// The Waxwane update badge.
    public var appUpdateBadge: String?
    public var isStale: Bool

    public init(
        updatedText: String, displayLabel: String, updateBadge: String?, appUpdateBadge: String? = nil,
        isStale: Bool
    ) {
        self.updatedText = updatedText
        self.displayLabel = displayLabel
        self.updateBadge = updateBadge
        self.appUpdateBadge = appUpdateBadge
        self.isStale = isStale
    }

    /// A reading never counts as stale before this age, however short the refresh interval.
    static let minimumStaleAge: TimeInterval = 15 * 60

    /// - Parameters:
    ///   - updatedAt: When the oldest data on show was read, or nil if nothing on show was read live.
    ///   - isCached: Whether any of the data on show is still Waxwane's saved snapshot.
    ///   - savedAt: When the oldest saved data on show was read; nil when that age isn't known, which
    ///     leaves a live agent's age out of the "Saved data" wording.
    public static func make(
        updatedAt: Date?,
        isCached: Bool,
        savedAt: Date?,
        interval: RefreshInterval,
        display: DisplayMode,
        updateAvailable: String?,
        appUpdateBadge: String?,
        now: Date
    ) -> FooterModel {
        var updatedText = isCached ? "Showing saved data" : ""
        var isStale = false
        if let updatedAt {
            let age = now.timeIntervalSince(updatedAt)
            isStale = age > max(3 * TimeInterval(interval.rawValue), minimumStaleAge)
            if !isCached {
                updatedText = "Updated " + AgeText.ago(age) + (isStale ? " · stale" : "")
            }
        }
        if isCached, let savedAt {
            let savedAge = now.timeIntervalSince(savedAt)
            if savedAge >= 60 { updatedText = "Saved data from " + AgeText.ago(savedAge) }
        }
        return FooterModel(
            updatedText: updatedText,
            displayLabel: display == .used ? "Display: Used" : "Display: Remaining",
            updateBadge: updateAvailable == nil ? nil : "cswap Update Available",
            appUpdateBadge: appUpdateBadge,
            isStale: isStale)
    }
}
