import Foundation

/// Sample data mirroring `designs/waxwane-orbit.svg`, for the preview window and SwiftUI previews.
public enum PreviewFixtures {
    /// Every date is relative to `now`, so countdowns read as in the design at any moment.
    public static func snapshot(now: Date) -> Snapshot {
        func at(days: Double = 0, hours: Double = 0, minutes: Double = 0) -> Date {
            now.addingTimeInterval(((days * 24 + hours) * 60 + minutes) * 60)
        }

        let personal = Account(
            id: .claude(number: 1, email: "personal@example.com"),
            agent: .claudeCode,
            displayName: "Personal",
            email: "personal@example.com",
            claudeNumber: 1,
            isActive: true,
            canSwitch: true,
            windows: [
                UsageWindow(kind: .fiveHour, usedPercent: 38, resetsAt: at(hours: 2, minutes: 14)),
                UsageWindow(kind: .weekly, usedPercent: 62, resetsAt: at(days: 3, hours: 6)),
            ],
            planLabel: "Max",
            fetchedAt: now)

        let work = Account(
            id: .claude(number: 2, email: "work@example.com"),
            agent: .claudeCode,
            displayName: "Work",
            email: "work@example.com",
            claudeNumber: 2,
            canSwitch: true,
            windows: [
                UsageWindow(kind: .fiveHour, usedPercent: 16, resetsAt: at(hours: 1, minutes: 42)),
                UsageWindow(kind: .weekly, usedPercent: 33, resetsAt: at(days: 5, hours: 2)),
            ],
            planLabel: "Max",
            fetchedAt: now)

        let codex = Account(
            id: .codexMain,
            agent: .codex,
            displayName: "Personal",
            email: "personal@example.com",
            windows: [
                UsageWindow(kind: .fiveHour, usedPercent: 29, resetsAt: at(hours: 4, minutes: 6)),
                UsageWindow(kind: .weekly, usedPercent: 48, resetsAt: at(days: 4, hours: 11)),
            ],
            resetCredits: ResetCredits(
                availableCount: 1,
                credits: [ResetCredit(id: "preview-credit", title: "Usage reset", expiresAt: at(days: 7))]),
            planLabel: "Plus",
            fetchedAt: now)

        return Snapshot(accounts: [personal, work, codex], takenAt: now)
    }
}
