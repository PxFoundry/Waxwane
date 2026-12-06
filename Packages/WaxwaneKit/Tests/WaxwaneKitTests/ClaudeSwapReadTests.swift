import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct ClaudeSwapReadTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    private func cli(
        _ name: String, exitCode: Int32 = 0, locator: FakeLocator = FakeLocator()
    ) throws -> (ClaudeSwapCLI, FakeRunner) {
        let data = try fixture(name)
        let runner = FakeRunner { _ in
            ProcessResult(exitCode: exitCode, stdout: data, stderr: Data())
        }
        return (ClaudeSwapCLI(runner: runner, locator: locator), runner)
    }

    @Test func mapsActiveAccount() async throws {
        let (cli, runner) = try cli("cswap-list")
        let accounts = try await cli.accounts(detail: .full)
        let a = try #require(accounts.first)
        #expect(a.displayName == "Personal")
        #expect(a.isActive)
        #expect(a.canSwitch)
        #expect(a.claudeNumber == 1)
        #expect(a.window(.fiveHour)?.usedPercent == 38)
        #expect(a.window(.scoped(name: "Fable"))?.usedPercent == 12)
        #expect(a.extraUsage?.limit == 50)
        #expect(a.planLabel == "Max")
        #expect(a.status == .ok)
        #expect(a.resetCredits == nil)
        let command = try #require(runner.commands.first)
        #expect(command.arguments == ["list", "--json"])
        #expect(command.executable == URL(filePath: "/fake/cswap"))
        #expect(command.environment == FakeLocator().childEnvironment)
    }

    /// The alias is kept apart from the display name, so renaming starts from the alias, not the
    /// email name shown in its absence.
    @Test func keepsTheAliasApartFromTheDisplayName() async throws {
        let (cli, _) = try cli("cswap-list")
        let accounts = try await cli.accounts(detail: .full)
        #expect(accounts.first?.alias == "Personal")
        #expect(accounts.last?.alias == nil)
        #expect(accounts.last?.displayName == "work")
    }

    @Test func usesLastGoodWhenUsageNull() async throws {
        let (cli, _) = try cli("cswap-list")
        let accounts = try await cli.accounts(detail: .background)
        let b = try #require(accounts.last)
        #expect(b.displayName == "work")
        #expect(b.window(.weekly)?.usedPercent == 33)
        #expect(b.isDisabled)
        #expect(b.status == .unavailable(message: "rate limited"))
        #expect(b.fetchedAt == ISO8601DateFormatter().date(from: "2026-12-05T11:00:00Z"))
    }

    @Test func parsesResetDates() {
        let expected = ISO8601DateFormatter().date(from: "2026-12-05T15:30:00Z")
        #expect(ClaudeSwapCLI.parseDate("2026-12-05T15:30:00+00:00") == expected)
        #expect(ClaudeSwapCLI.parseDate("2026-12-05T15:30:00Z") == expected)
        let frac = ClaudeSwapCLI.parseDate("2026-12-05T15:29:59.989822+00:00")
        #expect(frac != nil)
        #expect(abs(frac!.timeIntervalSince(expected!) + 0.010178) < 0.001)
        #expect(ClaudeSwapCLI.parseDate("2026-12-05T17:30:00+02:00") == expected)
        #expect(ClaudeSwapCLI.parseDate(nil) == nil)
    }

    @Test func mapsEveryStatus() async throws {
        let (cli, _) = try cli("cswap-list-statuses")
        let statuses = try await cli.accounts(detail: .full).map(\.status)
        #expect(statuses == [
            .ok, .tokenExpired, .apiKey, .keychainUnavailable, .reloginRequired,
            .foreignCredential, .noCredentials, .unavailable(message: "boom"), .unavailable(message: nil),
        ])
    }

    @Test func rejectsUnknownSchema() async throws {
        let (cli, _) = try cli("cswap-list-schema2")
        await #expect(throws: WaxwaneError.unsupportedSchema(2)) {
            try await cli.accounts(detail: .full)
        }
    }

    @Test func surfacesErrorEnvelope() async throws {
        let (cli, _) = try cli("cswap-error", exitCode: 1)
        await #expect(throws: WaxwaneError.commandFailed(
            command: "cswap list --json", message: "No accounts are managed yet")) {
            try await cli.accounts(detail: .full)
        }
    }

    @Test func surfacesErrorEnvelopeOnExitZero() async throws {
        let (cli, _) = try cli("cswap-error", exitCode: 0)
        await #expect(throws: WaxwaneError.commandFailed(
            command: "cswap list --json", message: "No accounts are managed yet")) {
            try await cli.accounts(detail: .full)
        }
    }

    @Test func spendWithoutUsedKeepsExtraUsage() {
        let json = #"""
        {"number":1,"email":"a@b.c","active":true,"usageStatus":"ok",
         "usage":{"spend":{"limit":50.0,"pct":12.0,"currency":"USD"}}}
        """#
        let dto = try! JSONDecoder().decode(CswapAccountDTO.self, from: Data(json.utf8))
        let extra = ClaudeSwapCLI.map(dto).extraUsage
        #expect(extra?.usedPercent == 12)
        #expect(extra?.limit == 50)
        #expect(extra?.used == 6)
    }

    @Test func spendWithOnlyALimitIsNotExtraUsage() {
        let json = #"""
        {"number":1,"email":"a@b.c","active":true,"usageStatus":"ok","usage":{"spend":{"limit":50.0}}}
        """#
        let dto = try! JSONDecoder().decode(CswapAccountDTO.self, from: Data(json.utf8))
        #expect(ClaudeSwapCLI.map(dto).extraUsage == nil)
    }

    @Test func errorEnvelopeWithoutMessageStillFails() async throws {
        let runner = FakeRunner { _ in
            ProcessResult(exitCode: 0, stdout: Data(#"{"schemaVersion":1,"error":{"type":"cli_error"}}"#.utf8), stderr: Data())
        }
        let cli = ClaudeSwapCLI(runner: runner, locator: FakeLocator())
        await #expect(throws: WaxwaneError.commandFailed(command: "cswap list --json", message: "claude-swap reported an error")) {
            try await cli.accounts(detail: .full)
        }
    }

    @Test func unparseableDateKeepsTheRestOfTheRecord() {
        let json = #"""
        {"number":1,"email":"a@b.c","active":true,"usageStatus":"ok","usageFetchedAt":"yesterday",
         "usage":{"fiveHour":{"pct":40.0,"resetsAt":"soon"},"spend":{"used":1.0,"pct":2.0,"resetsAt":"later"}}}
        """#
        let dto = try! JSONDecoder().decode(CswapAccountDTO.self, from: Data(json.utf8))
        let account = ClaudeSwapCLI.map(dto)
        #expect(account.fetchedAt == nil)
        #expect(account.windows == [UsageWindow(kind: .fiveHour, usedPercent: 40, resetsAt: nil)])
        #expect(account.extraUsage?.used == 1)
        #expect(account.extraUsage?.resetsAt == nil)
    }

    @Test func fallsBackToStderrWithoutEnvelope() async throws {
        let runner = FakeRunner { _ in ProcessResult(exitCode: 2, stdout: Data(), stderr: Data("boom\n".utf8)) }
        let cli = ClaudeSwapCLI(runner: runner, locator: FakeLocator())
        await #expect(throws: WaxwaneError.commandFailed(command: "cswap list --json", message: "boom")) {
            try await cli.accounts(detail: .full)
        }
    }

    @Test func missingExecutable() async throws {
        let (cli, runner) = try cli("cswap-list", locator: FakeLocator(found: false))
        await #expect(throws: WaxwaneError.executableNotFound("cswap")) {
            try await cli.accounts(detail: .full)
        }
        #expect(runner.commands.isEmpty)
    }
}
