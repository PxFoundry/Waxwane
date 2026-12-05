import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct CodexProviderTests {
    private static let now = Date(timeIntervalSince1970: 1_796_000_000)

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "waxwane-provider-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Copies the rollout fixture into a sessions directory with a known modification date.
    private func sessionsDirectory(mtime: Date) throws -> URL {
        let directory = try makeRoot().appending(path: "2026/12/05")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = try #require(Bundle.module.url(forResource: "rollout", withExtension: "jsonl"))
        let file = directory.appending(path: "rollout-2026-12-05T10-00-00-abc.jsonl")
        try FileManager.default.copyItem(at: source, to: file)
        try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: file.path(percentEncoded: false))
        return directory.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func emptyRollout() throws -> CodexRolloutReader {
        CodexRolloutReader(sessionsDirectory: try makeRoot())
    }

    // MARK: Mapping

    @Test func mapsWindowsByDuration() throws {
        let limits = try decode(CodexRateLimitsRead.self, #"""
            {"rateLimits":{"primary":{"usedPercent":2,"windowDurationMins":300,"resetsAt":1796508050},"secondary":{"usedPercent":3,"windowDurationMins":10080,"resetsAt":1796889073},"planType":"plus"}}
            """#)
        let account = CodexProvider.makeAccount(
            home: .main, account: nil, limits: limits, mainEmail: nil, fetchedAt: Self.now)
        #expect(account.id == .codexMain)
        #expect(account.agent == .codex)
        #expect(account.window(.fiveHour)?.usedPercent == 2)
        #expect(account.window(.fiveHour)?.resetsAt == Date(timeIntervalSince1970: 1_796_508_050))
        #expect(account.window(.weekly)?.usedPercent == 3)
        #expect(account.planLabel == "Plus")
        #expect(account.fetchedAt == Self.now)
        #expect(account.displayName == "Main")
        #expect(account.isActive)
    }

    @Test func otherDurationsAreScoped() throws {
        let limits = try decode(CodexRateLimitsRead.self, #"""
            {"rateLimits":{"primary":{"usedPercent":9,"windowDurationMins":60,"resetsAt":1796508050}}}
            """#)
        let account = CodexProvider.makeAccount(
            home: .main, account: nil, limits: limits, mainEmail: nil, fetchedAt: Self.now)
        #expect(account.windows.map(\.kind) == [.scoped(name: "1h")])
    }

    @Test func mapsResetCredits() throws {
        let limits = try decode(CodexRateLimitsRead.self, FakeCodexRPC.limitsJSON)
        let account = CodexProvider.makeAccount(
            home: .main, account: nil, limits: limits, mainEmail: nil, fetchedAt: Self.now)
        #expect(account.resetCredits?.availableCount == 1)
        #expect(account.resetCredits?.credits.first?.id == "c1")
        #expect(account.resetCredits?.credits.first?.expiresAt == Date(timeIntervalSince1970: 1_797_000_000))
    }

    @Test func codexNeverSwitchable() throws {
        let limits = try decode(CodexRateLimitsRead.self, FakeCodexRPC.limitsJSON)
        let extra = CodexHome(id: "abc", displayName: nil, isMain: false)
        let main = CodexProvider.makeAccount(
            home: .main, account: nil, limits: limits, mainEmail: nil, fetchedAt: Self.now)
        let other = CodexProvider.makeAccount(
            home: extra, account: nil, limits: limits, mainEmail: nil, fetchedAt: Self.now)
        #expect(!main.canSwitch)
        #expect(!other.canSwitch)
        #expect(!other.isActive)
        #expect(other.id == .codex(homeID: "abc"))
    }

    @Test func displayNameFallsBackToWorkspaceThenEmailPrefix() throws {
        let limits = try decode(CodexRateLimitsRead.self, FakeCodexRPC.limitsJSON)
        let extra = CodexHome(id: "abc", displayName: nil, isMain: false)
        let workspace = try decode(CodexAccountRead.self, #"{"account":{"email":"a@b.com","workspaceName":"Acme"}}"#)
        let plain = try decode(CodexAccountRead.self, #"{"account":{"email":"sam@b.com"}}"#)
        #expect(CodexProvider.makeAccount(
            home: extra, account: workspace.account, limits: limits, mainEmail: nil, fetchedAt: Self.now
        ).displayName == "Acme")
        #expect(CodexProvider.makeAccount(
            home: extra, account: plain.account, limits: limits, mainEmail: nil, fetchedAt: Self.now
        ).displayName == "sam")
    }

    @Test func flagsDuplicateOfMain() throws {
        let limits = try decode(CodexRateLimitsRead.self, FakeCodexRPC.limitsJSON)
        let extra = CodexHome(id: "abc", displayName: nil, isMain: false)
        let account = try decode(CodexAccountRead.self, #"{"account":{"email":"Main@Example.com"}}"#)
        let flagged = CodexProvider.makeAccount(
            home: extra, account: account.account, limits: limits, mainEmail: "main@example.com", fetchedAt: Self.now)
        #expect(flagged.status == .duplicateOfMain)
        let main = CodexProvider.makeAccount(
            home: .main, account: account.account, limits: limits, mainEmail: "main@example.com", fetchedAt: Self.now)
        #expect(main.status == .ok)
    }

    // MARK: Provider

    @Test func closesClientAfterSuccess() async throws {
        let rpc = FakeCodexRPC()
        let store = CodexHomeStore(root: try makeRoot())
        let provider = CodexProvider(store: store, connector: { _ in rpc }, rollout: try emptyRollout())
        let accounts = try await provider.accounts(detail: .full)
        #expect(accounts.count == 1)
        #expect(rpc.methods == ["account/read", "account/rateLimits/read"])
        #expect(rpc.closeCount == 1)
    }

    @Test func closesClientWhenReadThrows() async throws {
        let rpc = FakeCodexRPC(failing: ["account/rateLimits/read"])
        let store = CodexHomeStore(root: try makeRoot())
        let provider = CodexProvider(store: store, connector: { _ in rpc }, rollout: try emptyRollout())
        let accounts = try await provider.accounts(detail: .full)
        #expect(accounts.count == 1)
        #expect(accounts[0].status == .fetchFailed(message: "timed out"))
        #expect(rpc.closeCount == 1)
    }

    @Test func oneHomeFailingKeepsOthers() async throws {
        let store = CodexHomeStore(root: try makeRoot())
        let extra = try await store.createPendingHome()
        try await store.commit(extra, displayName: "Side")
        let rpc = FakeCodexRPC()
        let provider = CodexProvider(
            store: store,
            connector: { home in
                if home == nil { return rpc }
                throw WaxwaneError.timeout
            },
            rollout: try emptyRollout())
        let accounts = try await provider.accounts(detail: .full)
        #expect(accounts.count == 2)
        let main = try #require(accounts.first { $0.id == .codexMain })
        let side = try #require(accounts.first { $0.id == .codex(homeID: extra.id) })
        #expect(main.status == .ok)
        #expect(side.status == .fetchFailed(message: "timed out"))
        #expect(side.displayName == "Side")
    }

    @Test func mainFallsBackToRollout() async throws {
        let mtime = Date(timeIntervalSince1970: 1_796_100_000)
        let rollout = CodexRolloutReader(sessionsDirectory: try sessionsDirectory(mtime: mtime))
        let store = CodexHomeStore(root: try makeRoot())
        let provider = CodexProvider(store: store, connector: { _ in throw WaxwaneError.timeout }, rollout: rollout)
        let accounts = try await provider.accounts(detail: .full)
        let main = try #require(accounts.first)
        // Labelled as coming from the session log, so it isn't shown as a live reading.
        #expect(main.status == .sessionLog)
        #expect(main.window(.fiveHour)?.usedPercent == 1)
        #expect(main.window(.weekly)?.usedPercent == 3)
        #expect(main.window(.fiveHour)?.resetsAt == Date(timeIntervalSince1970: 1_796_508_050))
        #expect(main.resetCredits == nil)
        #expect(main.fetchedAt == mtime)
    }

    @Test func mainWithoutFallbackFails() async throws {
        let store = CodexHomeStore(root: try makeRoot())
        let provider = CodexProvider(
            store: store, connector: { _ in throw WaxwaneError.timeout }, rollout: try emptyRollout())
        let accounts = try await provider.accounts(detail: .full)
        #expect(accounts.first?.status == .fetchFailed(message: "timed out"))
    }

    @Test func backgroundExcludesCreditDetails() async throws {
        let store = CodexHomeStore(root: try makeRoot())
        let background = FakeCodexRPC()
        _ = try await CodexProvider(store: store, connector: { _ in background }, rollout: try emptyRollout())
            .accounts(detail: .background)
        #expect(background.limitsParams == [CodexRateLimitsParams(excludeResetCreditDetails: true)])

        let full = FakeCodexRPC()
        _ = try await CodexProvider(store: store, connector: { _ in full }, rollout: try emptyRollout())
            .accounts(detail: .full)
        #expect(full.limitsParams == [CodexRateLimitsParams(excludeResetCreditDetails: false)])
    }
}
