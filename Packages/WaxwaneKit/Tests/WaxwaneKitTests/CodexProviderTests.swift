import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct CodexProviderTests {
    private static let now = Date(timeIntervalSince1970: 1_796_000_000)

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    /// Removes each test's roots when the test ends.
    private let temporary = TemporaryDirectories("waxwane-provider")

    private func makeRoot() throws -> URL {
        try temporary.make()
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
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let provider = CodexProvider(store: store, connector: { _ in rpc }, rollout: try emptyRollout())
        let accounts = try await provider.accounts(detail: .full)
        #expect(accounts.count == 1)
        #expect(rpc.methods == ["account/read", "account/rateLimits/read"])
        #expect(rpc.closeCount == 1)
    }

    @Test func closesClientWhenReadThrows() async throws {
        let rpc = FakeCodexRPC(failing: ["account/rateLimits/read"])
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let provider = CodexProvider(store: store, connector: { _ in rpc }, rollout: try emptyRollout())
        let accounts = try await provider.accounts(detail: .full)
        #expect(accounts.count == 1)
        #expect(accounts[0].status == .fetchFailed(message: "Timed out"))
        #expect(rpc.closeCount == 1)
    }

    /// A read cancelled with its refresh says nothing about Codex, so it isn't shown as a failure or
    /// replaced by the session log: the cancellation goes to the coordinator, which ignores it.
    @Test func cancelledConnectionIsRethrown() async throws {
        let rollout = CodexRolloutReader(sessionsDirectory: try sessionsDirectory(mtime: Self.now))
        let provider = CodexProvider(
            store: CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain()),
            connector: { _ in throw CancellationError() },
            rollout: rollout)
        await #expect(throws: CancellationError.self) { try await provider.accounts(detail: .full) }
    }

    @Test func cancelledCallIsRethrownAndClosesTheClient() async throws {
        let rpc = CancellingCodexRPC()
        let provider = CodexProvider(
            store: CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain()),
            connector: { _ in rpc },
            rollout: try emptyRollout())
        await #expect(throws: CancellationError.self) { try await provider.accounts(detail: .full) }
        #expect(rpc.closeCount == 1)
    }

    /// Reads that finished although their task was cancelled aren't returned as current.
    @Test func cancellationDuringTheReadsIsThrownAfterThem() async throws {
        let rpc = FakeCodexRPC()
        let connecting = Occurrences()
        let proceed = Occurrences()
        let provider = CodexProvider(
            store: CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain()),
            connector: { _ in
                connecting.record()
                await proceed.wait(for: 1)
                return rpc
            },
            rollout: try emptyRollout())
        let read = Task { try await provider.accounts(detail: .full) }
        await connecting.wait(for: 1)
        read.cancel()
        proceed.record()
        await #expect(throws: CancellationError.self) { try await read.value }
        #expect(rpc.closeCount == 1)
    }

    @Test func oneHomeFailingKeepsOthers() async throws {
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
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
        #expect(side.status == .fetchFailed(message: "Timed out"))
        #expect(side.displayName == "Side")
    }

    @Test func mainFallsBackToRollout() async throws {
        let mtime = Date(timeIntervalSince1970: 1_796_100_000)
        let rollout = CodexRolloutReader(sessionsDirectory: try sessionsDirectory(mtime: mtime))
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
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
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let provider = CodexProvider(
            store: store, connector: { _ in throw WaxwaneError.timeout }, rollout: try emptyRollout())
        let accounts = try await provider.accounts(detail: .full)
        #expect(accounts.first?.status == .fetchFailed(message: "Timed out"))
    }

    @Test func backgroundExcludesCreditDetails() async throws {
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let background = FakeCodexRPC()
        _ = try await CodexProvider(store: store, connector: { _ in background }, rollout: try emptyRollout())
            .accounts(detail: .background)
        #expect(background.limitsParams == [CodexRateLimitsParams(excludeResetCreditDetails: true)])

        let full = FakeCodexRPC()
        _ = try await CodexProvider(store: store, connector: { _ in full }, rollout: try emptyRollout())
            .accounts(detail: .full)
        #expect(full.limitsParams == [CodexRateLimitsParams(excludeResetCreditDetails: false)])
    }

    // MARK: Follow-up A4–A6, A9

    private static func accountJSON(_ email: String) -> String {
        #"{"account":{"email":"\#(email)","planType":"plus","type":"chatgpt","workspaceName":null}}"#
    }

    /// Windows shorter than an hour, or not a whole number of hours, are labelled in minutes.
    @Test(arguments: [(30, "30m"), (60, "1h"), (90, "90m"), (120, "2h"), (1440, "1d"), (43200, "30d"), (2160, "36h")])
    func scopedWindowLabels(minutes: Int, label: String) throws {
        let limits = try decode(CodexRateLimitsRead.self, #"""
            {"rateLimits":{"primary":{"usedPercent":9,"windowDurationMins":\#(minutes),"resetsAt":1796508050}}}
            """#)
        let account = CodexProvider.makeAccount(
            home: .main, account: nil, limits: limits, mainEmail: nil, fetchedAt: Self.now)
        #expect(account.windows.map(\.kind) == [.scoped(name: label)])
    }

    /// Failure messages are readable, not Swift's description of the error.
    @Test func failureMessagesAreReadable() async throws {
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let extra = try await store.createPendingHome()
        try await store.commit(extra, displayName: "Side")
        let provider = CodexProvider(
            store: store,
            connector: { home in
                if home == nil { return FakeCodexRPC() }
                throw WaxwaneError.commandFailed(command: "codex app-server", message: "exited with status 1")
            },
            rollout: try emptyRollout())
        let accounts = try await provider.accounts(detail: .full)
        let side = try #require(accounts.first { $0.id == .codex(homeID: extra.id) })
        #expect(side.status == .fetchFailed(message: "exited with status 1"))
    }

    /// Without Codex installed and with no session logs there is nothing to read for Main, so it isn't
    /// shown as a failing account. Extra homes still say why they can't be read.
    @Test func mainIsOmittedWithoutCodexOrSessionLogs() async throws {
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let missing = CodexProvider(
            store: store, connector: { _ in throw WaxwaneError.executableNotFound("codex") },
            rollout: try emptyRollout())
        #expect(try await missing.accounts(detail: .full).isEmpty)

        let extra = try await store.createPendingHome()
        try await store.commit(extra, displayName: "Side")
        let accounts = try await missing.accounts(detail: .full)
        #expect(accounts.map(\.id) == [.codex(homeID: extra.id)])
        #expect(accounts.first?.status == .fetchFailed(message: "codex wasn't found"))
    }

    /// Codex missing but session logs present: Main still shows its session-log reading.
    @Test func mainUsesSessionLogsWithoutCodex() async throws {
        let rollout = CodexRolloutReader(sessionsDirectory: try sessionsDirectory(mtime: Self.now))
        let provider = CodexProvider(
            store: CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain()),
            connector: { _ in throw WaxwaneError.executableNotFound("codex") }, rollout: rollout)
        let accounts = try await provider.accounts(detail: .full)
        #expect(accounts.map(\.status) == [.sessionLog])
    }

    /// While Main is read from the session log, its email from the last live read still flags an
    /// extra home signed in to the same account.
    @Test func flagsDuplicateWhileMainIsOnTheSessionLog() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let extra = try await store.createPendingHome()
        try await store.commit(extra, displayName: "Side", email: "side@example.com")
        let mainRPC = FakeCodexRPC(account: Self.accountJSON("main@example.com"))
        let sideRPC = FakeCodexRPC(account: Self.accountJSON("Main@Example.com"))
        _ = try await CodexProvider(
            store: store, connector: { $0 == nil ? mainRPC : sideRPC }, rollout: try emptyRollout()
        ).accounts(detail: .full)

        // Next launch: main's app-server read fails and falls back to the session log.
        let rollout = CodexRolloutReader(sessionsDirectory: try sessionsDirectory(mtime: Self.now))
        let provider = CodexProvider(
            store: CodexHomeStore(root: root, keychain: FakeCodexKeychain()),
            connector: { home in
                if home == nil { throw WaxwaneError.timeout }
                return FakeCodexRPC(account: Self.accountJSON("Main@Example.com"))
            },
            rollout: rollout)
        let accounts = try await provider.accounts(detail: .full)
        let main = try #require(accounts.first { $0.id == .codexMain })
        let side = try #require(accounts.first { $0.id == .codex(homeID: extra.id) })
        #expect(main.status == .sessionLog)
        #expect(side.status == .duplicateOfMain)
    }

    /// A main home that is read live and signed out clears the remembered email.
    @Test func signedOutMainClearsTheRememberedEmail() async throws {
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let extra = try await store.createPendingHome()
        try await store.commit(extra, displayName: "Side")
        let signedIn = FakeCodexRPC(account: Self.accountJSON("main@example.com"))
        let side = FakeCodexRPC(account: Self.accountJSON("main@example.com"))
        _ = try await CodexProvider(
            store: store, connector: { $0 == nil ? signedIn : side }, rollout: try emptyRollout()
        ).accounts(detail: .full)
        let signedOut = FakeCodexRPC(account: #"{"account":null}"#)
        _ = try await CodexProvider(
            store: store, connector: { $0 == nil ? signedOut : side }, rollout: try emptyRollout()
        ).accounts(detail: .full)

        let rollout = CodexRolloutReader(sessionsDirectory: try sessionsDirectory(mtime: Self.now))
        let accounts = try await CodexProvider(
            store: store, connector: { home in
                if home == nil { throw WaxwaneError.timeout }
                return side
            },
            rollout: rollout
        ).accounts(detail: .full)
        #expect(accounts.first { $0.id == .codex(homeID: extra.id) }?.status == .ok)
    }

    /// An extra home whose live read reports no account is compared by the email stored when it was
    /// added.
    @Test func duplicateUsesTheExtraHomesStoredEmail() throws {
        let limits = try decode(CodexRateLimitsRead.self, FakeCodexRPC.limitsJSON)
        let extra = CodexHome(id: "abc", displayName: nil, isMain: false, email: "Main@Example.com")
        let account = CodexProvider.makeAccount(
            home: extra, account: nil, limits: limits, mainEmail: "main@example.com", fetchedAt: Self.now)
        #expect(account.status == .duplicateOfMain)
    }
}
