import Foundation

/// One row in the Orbit panel's "Other accounts" list.
public struct AccountRowModel: Identifiable, Equatable, Sendable {
    public var id: AccountID
    public var glyph: String
    public var title: String
    public var usageLine: String?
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
        let usage: [String] = [(WindowKind.fiveHour, "5h"), (.weekly, "Weekly")].compactMap { kind, label in
            guard let window = a.window(kind),
                  let used = EffectiveWindow.make(window, now: now).usedPercent
            else { return nil }
            return "\(label) \(formatter.percent(display.value(used))) \(suffix)"
        }

        let nextReset = a.windows
            .compactMap { EffectiveWindow.make($0, now: now).resetsAt }
            .filter { $0 > now }
            .min()

        return AccountRowModel(
            id: a.id,
            glyph: a.agent.glyph,
            title: "\(a.agent.shortName) · \(name)",
            usageLine: usage.isEmpty ? nil : usage.joined(separator: " · "),
            resetLine: nextReset.flatMap { formatter.countdown(to: $0, now: now) }.map { "Next reset in \($0)" },
            creditsChip: a.resetCredits?.chip,
            statusNote: a.status.note,
            // Codex accounts are never switched from Waxwane (spec §8.2).
            showsSwitch: a.agent == .claudeCode && a.canSwitch && !a.isActive && !a.isDisabled,
            isDimmed: a.isDisabled,
            pausedTag: a.isDisabled ? "Paused" : nil)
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
