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
    public var statusNote: String?
    public var showsSwitch: Bool
    public var isDimmed: Bool
    public var pausedTag: String?

    /// Longest name shown in full; longer names keep one character fewer plus an ellipsis.
    static let maxNameLength = 24

    public static func make(_ a: Account, display: DisplayMode, formatter: UsageFormatter, now: Date) -> AccountRowModel {
        let name = a.displayName.count > maxNameLength
            ? String(a.displayName.prefix(maxNameLength - 1)) + "…"
            : a.displayName

        let suffix = display == .used ? "used" : "left"
        let usage: [UsageSegment] = [(WindowKind.fiveHour, "5h"), (.weekly, "Weekly")].compactMap { kind, label in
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
            statusNote: a.statusNote(now: now),
            // Codex accounts are never switched from Waxwane (spec §8.2).
            showsSwitch: a.agent == .claudeCode && a.canSwitch && !a.isActive && !a.isDisabled,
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
}
