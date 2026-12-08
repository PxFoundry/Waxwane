import Foundation

/// One row in the Orbit panel's "Other accounts" list.
public struct AccountRowModel: Identifiable, Equatable, Sendable {
    public var id: AccountID
    public var glyph: String
    public var title: String
    public var usageLine: String?
    /// The parts of `usageLine`, so a view can style each label and value.
    public var usageSegments: [UsageSegment]
    public var resetLine: String?
    public var creditsChip: String?
    public var creditsExpiry: String?
    public var statusNote: String?
    public var showsSwitch: Bool
    public var isDimmed: Bool
    public var pausedTag: String?

    public init(
        id: AccountID, glyph: String, title: String, usageLine: String?, usageSegments: [UsageSegment],
        resetLine: String?, creditsChip: String?, creditsExpiry: String?, statusNote: String?,
        showsSwitch: Bool, isDimmed: Bool, pausedTag: String?
    ) {
        self.id = id; self.glyph = glyph; self.title = title; self.usageLine = usageLine
        self.usageSegments = usageSegments; self.resetLine = resetLine; self.creditsChip = creditsChip
        self.creditsExpiry = creditsExpiry; self.statusNote = statusNote; self.showsSwitch = showsSwitch
        self.isDimmed = isDimmed; self.pausedTag = pausedTag
    }

    /// Longest name shown in full; longer names keep one character fewer plus an ellipsis.
    static let maxNameLength = 24

    public static func make(_ a: Account, display: DisplayMode, formatter: UsageFormatter, now: Date) -> AccountRowModel {
        let name = a.displayName.count > maxNameLength
            ? String(a.displayName.prefix(maxNameLength - 1)) + "…"
            : a.displayName

        let suffix = display == .used ? "used" : "left"
        // An account without 5-hour or weekly windows shows its others, labelled by their names.
        let kinds: [(WindowKind, String)] = a.hasStandardWindows
            ? [(.fiveHour, "5h"), (.weekly, "Weekly")]
            : a.windows.compactMap { window in
                guard case .scoped(let name) = window.kind else { return nil }
                return (window.kind, name)
            }
        let usage: [UsageSegment] = kinds.compactMap { kind, label in
            guard let window = a.window(kind),
                  let used = EffectiveWindow.make(window, now: now).usedPercent
            else { return nil }
            return UsageSegment(label: label, value: "\(formatter.percent(display.value(used))) \(suffix)")
        }

        let nextReset = a.windows
            .compactMap { EffectiveWindow.make($0, now: now).resetsAt }
            .filter { $0 > now }
            .min()

        return AccountRowModel(
            id: a.id,
            glyph: a.agent.glyph,
            title: "\(a.agent.shortName) · \(name)",
            usageLine: usage.isEmpty ? nil : usage.map { "\($0.label) \($0.value)" }.joined(separator: " · "),
            usageSegments: usage,
            resetLine: nextReset.flatMap { formatter.countdown(to: $0, now: now) }.map { "Next reset in \($0)" },
            creditsChip: a.resetCredits?.chip,
            creditsExpiry: a.resetCredits?.expiryText(formatter: formatter, now: now),
            statusNote: a.statusNote(now: now),
            showsSwitch: a.canSwitch && !a.isActive && !a.isDisabled,
            isDimmed: a.isDisabled,
            pausedTag: a.isDisabled ? "Paused" : nil)
    }
}

/// One window's part of a row's usage line: "5h" and "16% used".
public struct UsageSegment: Equatable, Sendable {
    public var label: String
    public var value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

extension Account {
    /// The status note, with its age for a reading from Codex's session log.
    func statusNote(now: Date) -> String? {
        guard status == .sessionLog, let fetchedAt, let note = status.note else { return status.note }
        return "\(note) · \(AgeText.ago(now.timeIntervalSince(fetchedAt)))"
    }
}

extension ResetCredits {
    /// "1 reset available", "2 resets available", or nil when there are none.
    var chip: String? {
        switch availableCount {
        case ..<1: nil
        case 1: "1 reset available"
        default: "\(availableCount) resets available"
        }
    }

    /// Hover text for the chip: "Expires Dec 12", or "Earliest expires Dec 12" with several credits.
    /// Nil when there are no credits available or none has a future expiry.
    func expiryText(formatter: UsageFormatter, now: Date) -> String? {
        guard availableCount >= 1,
              let soonest = credits.compactMap(\.expiresAt).filter({ $0 > now }).min()
        else { return nil }
        let date = formatter.shortDate(soonest, now: now)
        return availableCount == 1 ? "Expires \(date)" : "Earliest expires \(date)"
    }
}
