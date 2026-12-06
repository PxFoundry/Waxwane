import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct ModelTests {
    @Test func accountIDFormats() {
        #expect(AccountID.claude(number: 2, email: "a@b.c").rawValue == "claude:2:a@b.c")
        #expect(AccountID.codexMain.rawValue == "codex:main")
        #expect(AccountID.codex(homeID: "h1").rawValue == "codex:h1")
    }

    @Test func snapshotRoundTrips() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let claude = Account(
            id: .claude(number: 1, email: "a@b.c"), agent: .claudeCode, displayName: "A",
            email: "a@b.c", claudeNumber: 1, isActive: true, canSwitch: true,
            status: .fetchFailed(message: "x"),
            windows: [
                UsageWindow(kind: .fiveHour, usedPercent: 12, resetsAt: date),
                UsageWindow(kind: .scoped(name: "Fable"), usedPercent: 3),
            ],
            extraUsage: ExtraUsage(usedPercent: 5, used: 1, limit: 20, currency: "USD"),
            planLabel: "Max", fetchedAt: date)
        let codex = Account(
            id: .codexMain, agent: .codex, displayName: "C",
            status: .unavailable(message: nil),
            windows: [UsageWindow(kind: .weekly, usedPercent: 40)],
            resetCredits: ResetCredits(availableCount: 1, credits: [ResetCredit(id: "r", title: "t", expiresAt: date)]))
        let snapshot = Snapshot(accounts: [claude, codex], takenAt: date)
        let data = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(Snapshot.self, from: data) == snapshot)
        #expect(claude.window(.scoped(name: "Fable"))?.usedPercent == 3)
        #expect(claude.window(.weekly) == nil)
    }

    @Test func statusNotes() {
        #expect(AccountStatus.reloginRequired.note == "re-login needed")
        #expect(AccountStatus.ok.note == nil)
        #expect(AccountStatus.fetchFailed(message: "x").note == "couldn't read usage")
    }

    @Test func agentNames() {
        #expect(Agent.claudeCode.displayName == "Claude Code")
        #expect(Agent.codex.glyph == "◈")
    }

    /// The empty panel's button for each agent.
    @Test func addAccountTitles() {
        #expect(Agent.claudeCode.addAccountTitle == "Add Claude account")
        #expect(Agent.codex.addAccountTitle == "Add Codex account")
    }

    @Test func missingValueIsADash() {
        #expect(UsageFormatter.missingValue == "—")
    }
}
