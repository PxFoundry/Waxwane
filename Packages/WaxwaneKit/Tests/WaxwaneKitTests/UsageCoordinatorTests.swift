import Foundation
import Testing
@testable import WaxwaneKit

@MainActor
@Suite(.timeLimit(.minutes(1))) struct UsageCoordinatorTests {
    private nonisolated static let now = Date(timeIntervalSince1970: 1_796_000_000)

    private func account(_ agent: Agent, _ name: String) -> Account {
        Account(id: AccountID(rawValue: "\(agent.rawValue):\(name)"), agent: agent, displayName: name)
    }

    private func makeCoordinator(
        _ providers: [any UsageProvider],
        cache: FakeSnapshotCache = FakeSnapshotCache(),
        sleeper: FakeSleeper = FakeSleeper()
    ) -> UsageCoordinator {
        UsageCoordinator(
            providers: providers,
            cache: cache,
            now: { Self.now },
            sleep: { try await sleeper.sleep($0) }
        )
    }

    // MARK: Cache

    @Test func cachedThenLive() async {
        let cachedAccount = account(.claudeCode, "cached")
        let cache = FakeSnapshotCache(Snapshot(accounts: [cachedAccount], takenAt: Date(timeIntervalSince1970: 1_700_000_000)))
        let live = account(.claudeCode, "live")
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([live])])
        let coordinator = makeCoordinator([claude], cache: cache)

        await coordinator.loadCached()
        #expect(coordinator.isShowingCachedSnapshot)
        #expect(coordinator.snapshot.accounts == [cachedAccount])
        #expect(coordinator.lastLiveUpdate == nil)

        await coordinator.refresh(detail: .full)
        #expect(!coordinator.isShowingCachedSnapshot)
        #expect(coordinator.lastLiveUpdate == Self.now)
        #expect(coordinator.snapshot == Snapshot(accounts: [live], takenAt: Self.now))
        #expect(await claude.details == [.full])
        #expect(await cache.saved == [coordinator.snapshot])
    }

    @Test func loadCachedWithoutCacheStaysEmpty() async {
        let coordinator = makeCoordinator([])
        await coordinator.loadCached()
        #expect(coordinator.snapshot == .empty)
        #expect(!coordinator.isShowingCachedSnapshot)
    }

    @Test func cachedSnapshotNeverReplacesLiveData() async {
        let live = account(.claudeCode, "live")
        let cache = FakeSnapshotCache(Snapshot(accounts: [account(.claudeCode, "cached")], takenAt: .distantPast))
        let coordinator = makeCoordinator([FakeUsageProvider(agent: .claudeCode, results: [.success([live])])], cache: cache)

        await coordinator.refresh(detail: .background)
        await coordinator.loadCached()
        #expect(coordinator.snapshot.accounts == [live])
        #expect(!coordinator.isShowingCachedSnapshot)
    }

    // MARK: Failures

    @Test func claudeProviderFailureKeepsCodex() async {
        let codexAccount = account(.codex, "main")
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.failure(WaxwaneError.executableNotFound("cswap"))])
        let codex = FakeUsageProvider(agent: .codex, results: [.success([codexAccount])])
        let cache = FakeSnapshotCache()
        let coordinator = makeCoordinator([claude, codex], cache: cache)

        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts == [codexAccount])
        #expect(coordinator.providerErrors[.claudeCode] == .executableNotFound("cswap"))
        #expect(coordinator.providerErrors[.codex] == nil)
        #expect(await cache.saved.count == 1)
    }

    @Test func failureKeepsPreviousAccounts() async {
        let claudeAccount = account(.claudeCode, "one")
        let claude = FakeUsageProvider(agent: .claudeCode, results: [
            .success([claudeAccount]),
            .failure(WaxwaneError.timeout),
            .success([claudeAccount]),
        ])
        let cache = FakeSnapshotCache()
        let coordinator = makeCoordinator([claude], cache: cache)

        await coordinator.refresh(detail: .background)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts == [claudeAccount])
        #expect(coordinator.providerErrors[.claudeCode] == .timeout)
        #expect(await cache.saved.count == 1)

        await coordinator.refresh(detail: .background)
        #expect(coordinator.providerErrors[.claudeCode] == nil)
    }

    @Test func nonWaxwaneErrorBecomesCommandFailed() async {
        struct Boom: Error {}
        let codex = FakeUsageProvider(agent: .codex, results: [.failure(Boom())])
        let coordinator = makeCoordinator([codex])

        await coordinator.refresh(detail: .background)
        #expect(coordinator.providerErrors[.codex] == .commandFailed(command: "codex", message: String(describing: Boom())))
        #expect(coordinator.lastLiveUpdate == nil)
        #expect(coordinator.snapshot == .empty)
    }

    @Test func oldestLiveUpdateStaysAtFailingProvidersLastSuccess() async {
        let clock = ManualClock(Self.now)
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([account(.claudeCode, "a")])])
        let codex = FakeUsageProvider(
            agent: .codex, results: [.success([account(.codex, "b")]), .failure(WaxwaneError.timeout)])
        let coordinator = UsageCoordinator(
            providers: [claude, codex], cache: FakeSnapshotCache(), now: { clock.now() })
        #expect(coordinator.oldestLiveUpdate == nil)

        await coordinator.refresh(detail: .background)
        #expect(coordinator.oldestLiveUpdate == Self.now)

        clock.advance(by: 60)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.providerErrors[.codex] == .timeout)
        #expect(coordinator.lastLiveUpdate == Self.now.addingTimeInterval(60))
        #expect(coordinator.oldestLiveUpdate == Self.now)
    }

    @Test func oldestLiveUpdateIgnoresProvidersThatNeverSucceeded() async {
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([account(.claudeCode, "a")])])
        let codex = FakeUsageProvider(agent: .codex, results: [.failure(WaxwaneError.timeout)])
        let coordinator = makeCoordinator([claude, codex])
        await coordinator.refresh(detail: .background)
        #expect(coordinator.oldestLiveUpdate == Self.now)
    }

    // MARK: Concurrency and ordering

    @Test func overlappingRefreshSkipsBusyProvider() async {
        let gate = FetchGate()
        let claudeAccount = account(.claudeCode, "slow")
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([claudeAccount])], gate: gate)
        let codexAccount = account(.codex, "fast")
        let codex = FakeUsageProvider(agent: .codex, results: [.success([codexAccount])])
        let coordinator = makeCoordinator([claude, codex])

        let first = Task { await coordinator.refresh(detail: .background) }
        await gate.arrivals.wait(for: 1)
        // Codex leaves the in-flight set when its result is applied, so wait for that too.
        for await accounts in Observations({ coordinator.snapshot.accounts }) where accounts.contains(codexAccount) {
            break
        }
        await coordinator.refresh(detail: .background)
        #expect(await claude.callCount == 1)
        #expect(await codex.callCount == 2)

        gate.open()
        await first.value
        #expect(coordinator.snapshot.accounts.contains(claudeAccount))

        await coordinator.refresh(detail: .background)
        #expect(await claude.callCount == 2)
    }

    @Test func claudeAccountsFirst() async {
        let codexAccounts = [account(.codex, "b"), account(.codex, "a")]
        let claudeAccounts = [account(.claudeCode, "z"), account(.claudeCode, "y")]
        let codex = FakeUsageProvider(agent: .codex, results: [.success(codexAccounts)])
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success(claudeAccounts)])
        let coordinator = makeCoordinator([codex, claude])

        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts == claudeAccounts + codexAccounts)
    }

    // MARK: Loop

    @Test func loopRefreshesThenSleepsAndRestartsOnIntervalChange() async {
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([account(.claudeCode, "one")])])
        let sleeper = FakeSleeper()
        let coordinator = makeCoordinator([claude], sleeper: sleeper)

        coordinator.start(interval: .thirty)
        await sleeper.sleeps.wait(for: 1)
        #expect(await claude.details == [.background])
        #expect(sleeper.durations == [.seconds(30)])

        coordinator.setInterval(.fiveMinutes)
        await sleeper.cancellations.wait(for: 1)
        await sleeper.sleeps.wait(for: 2)
        #expect(await claude.details == [.background, .background])
        #expect(sleeper.durations == [.seconds(30), .seconds(300)])

        coordinator.stop()
        await sleeper.cancellations.wait(for: 2)
        #expect(await claude.callCount == 2)
        #expect(sleeper.sleeps.count == 2)
    }

    @Test func intervalChangeLetsInFlightRefreshFinishThenRefreshesAgain() async {
        let gate = FetchGate()
        let claudeAccount = account(.claudeCode, "one")
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([claudeAccount])], gate: gate)
        let sleeper = FakeSleeper()
        let coordinator = makeCoordinator([claude], sleeper: sleeper)

        coordinator.start(interval: .thirty)
        await gate.arrivals.wait(for: 1)
        coordinator.setInterval(.fiveMinutes)
        gate.open()

        await sleeper.sleeps.wait(for: 1)
        #expect(sleeper.durations == [.seconds(300)])
        #expect(await claude.callCount == 2)
        #expect(coordinator.snapshot.accounts == [claudeAccount])
        #expect(coordinator.providerErrors.isEmpty)

        coordinator.stop()
        await sleeper.cancellations.wait(for: 1)
    }
}
