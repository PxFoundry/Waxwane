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
        #expect(coordinator.snapshot == Snapshot(accounts: [live], takenAt: Self.now, updatedAt: [.claudeCode: Self.now]))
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

    // MARK: Reads

    @Test func reportsEachLiveReadButNotTheCacheOrFailures() async {
        let codexAccount = account(.codex, "main")
        let cache = FakeSnapshotCache(Snapshot(accounts: [account(.claudeCode, "cached")], takenAt: .distantPast))
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.failure(WaxwaneError.executableNotFound("cswap"))])
        let codex = FakeUsageProvider(agent: .codex, results: [.success([codexAccount])])
        let coordinator = makeCoordinator([claude, codex], cache: cache)
        var reads: [(Agent, [Account])] = []
        coordinator.onAccountsRead = { reads.append(($0, $1)) }

        await coordinator.loadCached()
        await coordinator.refresh(detail: .background)
        #expect(reads.map(\.0) == [.codex])
        #expect(reads.first?.1 == [codexAccount])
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

    @Test func oldestUpdateStaysAtFailingProvidersLastSuccess() async {
        let clock = ManualClock(Self.now)
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([account(.claudeCode, "a")])])
        let codex = FakeUsageProvider(
            agent: .codex, results: [.success([account(.codex, "b")]), .failure(WaxwaneError.timeout)])
        let coordinator = UsageCoordinator(
            providers: [claude, codex], cache: FakeSnapshotCache(), now: { clock.now() })
        #expect(coordinator.oldestUpdate == nil)

        await coordinator.refresh(detail: .background)
        #expect(coordinator.oldestUpdate == Self.now)

        clock.advance(by: 60)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.providerErrors[.codex] == .timeout)
        #expect(coordinator.lastLiveUpdate == Self.now.addingTimeInterval(60))
        #expect(coordinator.oldestUpdate == Self.now)
    }

    @Test func oldestUpdateIgnoresProvidersThatNeverSucceeded() async {
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([account(.claudeCode, "a")])])
        let codex = FakeUsageProvider(agent: .codex, results: [.failure(WaxwaneError.timeout)])
        let coordinator = makeCoordinator([claude, codex])
        await coordinator.refresh(detail: .background)
        #expect(coordinator.oldestUpdate == Self.now)
    }

    // MARK: Freshness per agent (cached data is never presented as fresh)

    /// Launching with a cache while `cswap list` fails: Codex succeeding must not make the cached
    /// Claude numbers look fresh.
    @Test func cachedAgentKeepsItsAgeWhileItsProviderFails() async {
        let twoHoursAgo = Self.now.addingTimeInterval(-2 * 3600)
        let cached = account(.claudeCode, "cached")
        let cache = FakeSnapshotCache(Snapshot(accounts: [cached], takenAt: twoHoursAgo))
        let claude = FakeUsageProvider(
            agent: .claudeCode, results: [.failure(WaxwaneError.commandFailed(command: "cswap list", message: "x"))])
        let codex = FakeUsageProvider(agent: .codex, results: [.success([account(.codex, "main")])])
        let coordinator = makeCoordinator([claude, codex], cache: cache)

        await coordinator.loadCached()
        #expect(coordinator.oldestUpdate == twoHoursAgo)
        await coordinator.refresh(detail: .background)

        #expect(coordinator.snapshot.accounts.contains(cached))
        #expect(coordinator.isShowingCachedSnapshot)
        #expect(coordinator.cachedAgents == [.claudeCode])
        #expect(coordinator.oldestUpdate == twoHoursAgo)
        #expect(coordinator.updatedAt == [.claudeCode: twoHoursAgo, .codex: Self.now])
    }

    @Test func cachedAgentTurnsLiveWhenItsProviderSucceeds() async {
        let cache = FakeSnapshotCache(
            Snapshot(accounts: [account(.claudeCode, "c"), account(.codex, "x")], takenAt: .distantPast))
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([account(.claudeCode, "c")])])
        let codex = FakeUsageProvider(agent: .codex, results: [.failure(WaxwaneError.timeout)])
        let coordinator = makeCoordinator([claude, codex], cache: cache)

        await coordinator.loadCached()
        #expect(coordinator.cachedAgents == [.claudeCode, .codex])
        await coordinator.refresh(detail: .background)
        #expect(coordinator.cachedAgents == [.codex])
        #expect(coordinator.isShowingCachedSnapshot)
        #expect(coordinator.oldestUpdate == .distantPast)
    }

    /// The cache records each agent's own age, so one agent's success doesn't refresh another's.
    @Test func perAgentAgesSurviveTheCache() async {
        let clock = ManualClock(Self.now)
        let cache = FakeSnapshotCache()
        let claude = FakeUsageProvider(
            agent: .claudeCode, results: [.success([account(.claudeCode, "c")]), .failure(WaxwaneError.timeout)])
        let codex = FakeUsageProvider(agent: .codex, results: [.success([account(.codex, "x")])])
        let coordinator = UsageCoordinator(providers: [claude, codex], cache: cache, now: { clock.now() })
        await coordinator.refresh(detail: .background)
        clock.advance(by: 3600)
        await coordinator.refresh(detail: .background)

        let saved = await cache.saved.last
        #expect(saved?.updatedAt == [.claudeCode: Self.now, .codex: Self.now.addingTimeInterval(3600)])

        let relaunched = UsageCoordinator(providers: [], cache: cache, now: { clock.now() })
        await relaunched.loadCached()
        #expect(relaunched.oldestUpdate == Self.now)
    }

    /// A cache from before per-agent ages were stored falls back to its `takenAt`.
    @Test func cacheWithoutPerAgentAgesUsesTakenAt() throws {
        let json = #"{"accounts":[],"takenAt":0}"#
        let decoded = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        #expect(decoded.updatedAt.isEmpty)
        let encoded = try JSONEncoder().encode(Snapshot(accounts: [], takenAt: Self.now, updatedAt: [.codex: Self.now]))
        #expect(try JSONDecoder().decode(Snapshot.self, from: encoded).updatedAt == [.codex: Self.now])
    }

    /// Only agents that haven't read live yet are filled from the cache.
    @Test func cacheFillsOnlyAgentsWithoutLiveData() async {
        let live = account(.codex, "live")
        let cachedClaude = account(.claudeCode, "cached")
        /// Ignores saves, so the refresh below can't overwrite what the cache holds.
        struct FixedCache: SnapshotCaching {
            let stored: Snapshot
            func load() async -> Snapshot? { stored }
            func save(_ s: Snapshot) async {}
        }
        let cache = FixedCache(stored: Snapshot(accounts: [cachedClaude, account(.codex, "old")], takenAt: .distantPast))
        let codex = FakeUsageProvider(agent: .codex, results: [.success([live])])
        let coordinator = UsageCoordinator(providers: [codex], cache: cache, now: { Self.now })

        await coordinator.refresh(detail: .background)
        await coordinator.loadCached()
        #expect(coordinator.snapshot.accounts == [cachedClaude, live])
        #expect(coordinator.cachedAgents == [.claudeCode])
    }

    /// Readings from Codex's session log carry their own age and don't count as fresh.
    @Test func sessionLogReadingsAreNotFresh() async {
        var fromLog = account(.codex, "main")
        fromLog.status = .sessionLog
        fromLog.fetchedAt = Self.now.addingTimeInterval(-3 * 3600)
        var failed = account(.codex, "side")
        failed.status = .fetchFailed(message: "timed out")
        let codex = FakeUsageProvider(agent: .codex, results: [.success([fromLog, failed])])
        let coordinator = makeCoordinator([codex])

        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts == [fromLog, failed])
        #expect(coordinator.updatedAt[.codex] == nil)
        #expect(coordinator.oldestUpdate == nil)
    }

    // MARK: Concurrency and ordering

    /// A refresh asked for while a provider is still fetching, say after a user action, can't use that
    /// fetch, which may predate the action. One more fetch runs once it finishes, at the detail asked for.
    @Test func refreshOfABusyProviderFetchesAgainOnceItsFetchFinishes() async {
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
        // Both return without waiting for Claude; their requests make one more Claude fetch, in full.
        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .background)
        #expect(await claude.callCount == 1)
        #expect(await codex.callCount == 3)

        gate.open()
        await first.value
        #expect(await claude.details == [.background, .full])
        #expect(coordinator.snapshot.accounts.contains(claudeAccount))

        // Nothing is left over to fetch again.
        await coordinator.refresh(detail: .background)
        #expect(await claude.details == [.background, .full, .background])
    }

    /// Two requests at almost the same moment, the second no stronger than the fetch already in flight,
    /// make one fetch: that fetch can't predate whatever prompted the second.
    @Test func requestJustAfterAnEqualFetchStartedDoesNotFetchAgain() async {
        let clock = ManualClock(Self.now)
        let gate = FetchGate()
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([account(.claudeCode, "a")])], gate: gate)
        let coordinator = UsageCoordinator(providers: [claude], cache: FakeSnapshotCache(), now: { clock.now() })

        let first = Task { await coordinator.refresh(detail: .full) }
        await gate.arrivals.wait(for: 1)
        clock.advance(by: 0.1)
        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .background)
        gate.open()
        await first.value
        #expect(await claude.details == [.full])
    }

    /// A refresh after a change, such as a user action, always fetches again: however recently the fetch
    /// in flight started, it may predate the change.
    @Test func refreshAfterAChangeAlwaysFetchesAgain() async {
        let clock = ManualClock(Self.now)
        let gate = FetchGate()
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([account(.claudeCode, "a")])], gate: gate)
        let coordinator = UsageCoordinator(providers: [claude], cache: FakeSnapshotCache(), now: { clock.now() })

        let first = Task { await coordinator.refresh(detail: .full) }
        await gate.arrivals.wait(for: 1)
        await coordinator.refresh(detail: .full, afterChange: true)
        gate.open()
        await first.value
        #expect(await claude.details == [.full, .full])
    }

    /// A request for more detail than the fetch in flight, or one that comes a while after it started,
    /// still fetches again.
    @Test func strongerOrLaterRequestStillFetchesAgain() async {
        for (inFlight, requested, after) in [(FetchDetail.background, FetchDetail.full, 0.1), (.full, .full, 5)] {
            let clock = ManualClock(Self.now)
            let gate = FetchGate()
            let claude = FakeUsageProvider(
                agent: .claudeCode, results: [.success([account(.claudeCode, "a")])], gate: gate)
            let coordinator = UsageCoordinator(providers: [claude], cache: FakeSnapshotCache(), now: { clock.now() })

            let first = Task { await coordinator.refresh(detail: inFlight) }
            await gate.arrivals.wait(for: 1)
            clock.advance(by: after)
            await coordinator.refresh(detail: requested)
            gate.open()
            await first.value
            #expect(await claude.details == [inFlight, requested])
        }
    }

    /// Two refreshes that overlap save the cache one at a time, so the older snapshot can't land last.
    @Test func overlappingRefreshesSaveTheCacheInOrder() async {
        let fetchGate = FetchGate()
        let saveGate = FetchGate()
        let claudeAccount = account(.claudeCode, "slow")
        let codexAccount = account(.codex, "fast")
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([claudeAccount])], gate: fetchGate)
        let codex = FakeUsageProvider(agent: .codex, results: [.success([codexAccount])])
        let cache = FakeSnapshotCache(firstSaveGate: saveGate)
        let coordinator = makeCoordinator([claude, codex], cache: cache)

        let first = Task { await coordinator.refresh(detail: .background) }
        await fetchGate.arrivals.wait(for: 1)
        for await accounts in Observations({ coordinator.snapshot.accounts }) where accounts.contains(codexAccount) {
            break
        }
        // Fetches Codex alone; its save, of a snapshot without Claude, is held.
        let second = Task { await coordinator.refresh(detail: .background) }
        await saveGate.arrivals.wait(for: 1)

        fetchGate.open()
        for await accounts in Observations({ coordinator.snapshot.accounts }) where accounts.contains(claudeAccount) {
            break
        }
        // Gives a save that doesn't wait its turn the chance to overtake the held one.
        for _ in 0..<20 { await Task.yield() }
        saveGate.open()
        await first.value
        await second.value

        #expect(await cache.load() == coordinator.snapshot)
        #expect(await cache.saved.last == coordinator.snapshot)
    }

    /// A refresh cancelled with the task that asked for it says nothing about the providers' health,
    /// and leaves them free to fetch again.
    @Test func refreshCancelledWithItsCallerRecordsNoError() async {
        let gate = FetchGate()
        let claudeAccount = account(.claudeCode, "one")
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([claudeAccount])], gate: gate)
        let cache = FakeSnapshotCache()
        let coordinator = makeCoordinator([claude], cache: cache)

        let refresh = Task { await coordinator.refresh(detail: .full) }
        await gate.arrivals.wait(for: 1)
        refresh.cancel()
        await refresh.value
        #expect(coordinator.providerErrors.isEmpty)
        #expect(coordinator.snapshot == .empty)
        #expect(await cache.saved.isEmpty)

        gate.open()
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts == [claudeAccount])
        #expect(await claude.details == [.full, .background])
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

    // MARK: Reset-credit details

    /// A Codex account whose reset credits carry details, as a full read returns, or only a count, as
    /// a background read does.
    private func codexAccount(
        available: Int, credits: [ResetCredit], email: String? = "main@example.com"
    ) -> Account {
        Account(
            id: .codexMain, agent: .codex, displayName: "Main", email: email,
            resetCredits: ResetCredits(availableCount: available, credits: credits))
    }

    private nonisolated static let laterCredit = ResetCredit(
        id: "later", title: "Usage reset", expiresAt: now.addingTimeInterval(7 * 86_400))
    private nonisolated static let expiredCredit = ResetCredit(
        id: "expired", title: "Usage reset", expiresAt: now.addingTimeInterval(-60))

    /// Background polls ask Codex to leave the credit details out, so the expiry shown on hover
    /// comes from the last full read until the next one.
    @Test func backgroundReadKeepsTheLastFullReadsCreditDetails() async {
        let codex = FakeUsageProvider(agent: .codex, results: [
            .success([codexAccount(available: 1, credits: [Self.laterCredit])]),
            .success([codexAccount(available: 1, credits: [])]),
        ])
        let coordinator = makeCoordinator([codex])

        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts.first?.resetCredits
            == ResetCredits(availableCount: 1, credits: [Self.laterCredit]))
    }

    @Test func carriedCreditDetailsDropExpiredCredits() async {
        let codex = FakeUsageProvider(agent: .codex, results: [
            .success([codexAccount(available: 2, credits: [Self.laterCredit, Self.expiredCredit])]),
            .success([codexAccount(available: 1, credits: [])]),
        ])
        let coordinator = makeCoordinator([codex])

        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts.first?.resetCredits
            == ResetCredits(availableCount: 1, credits: [Self.laterCredit]))
    }

    /// A background read that says none are left, or a full read, is taken as it is.
    @Test func creditDetailsAreNotCarriedWhenNoneAreLeftOrTheReadIsFull() async {
        let codex = FakeUsageProvider(agent: .codex, results: [
            .success([codexAccount(available: 1, credits: [Self.laterCredit])]),
            .success([codexAccount(available: 0, credits: [])]),
            .success([codexAccount(available: 1, credits: [Self.laterCredit])]),
            .success([codexAccount(available: 1, credits: [])]),
        ])
        let coordinator = makeCoordinator([codex])

        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts.first?.resetCredits == ResetCredits(availableCount: 0, credits: []))

        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .full)
        #expect(coordinator.snapshot.accounts.first?.resetCredits == ResetCredits(availableCount: 1, credits: []))
    }

    /// When the count drops, the credit used was most likely the one expiring soonest, so only as many
    /// as are left are carried, those expiring latest. One with no expiry counts as latest.
    @Test func carriedCreditDetailsKeepOnlyTheLatestExpiringOnesStillAvailable() async {
        let soonerCredit = ResetCredit(id: "sooner", title: "Usage reset", expiresAt: Self.now.addingTimeInterval(86_400))
        let lastingCredit = ResetCredit(id: "lasting", title: "Usage reset", expiresAt: nil)
        let codex = FakeUsageProvider(agent: .codex, results: [
            .success([codexAccount(available: 2, credits: [soonerCredit, Self.laterCredit])]),
            .success([codexAccount(available: 1, credits: [])]),
            .success([codexAccount(available: 2, credits: [lastingCredit, soonerCredit])]),
            .success([codexAccount(available: 1, credits: [])]),
        ])
        let coordinator = makeCoordinator([codex])

        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts.first?.resetCredits
            == ResetCredits(availableCount: 1, credits: [Self.laterCredit]))

        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts.first?.resetCredits
            == ResetCredits(availableCount: 1, credits: [lastingCredit]))
    }

    /// `codex:main` names the home, not the login: once it signs in to another account, or either
    /// reading has no email to tell, the earlier account's details aren't carried.
    @Test func creditDetailsAreCarriedOnlyForTheSameLogin() async {
        let codex = FakeUsageProvider(agent: .codex, results: [
            .success([codexAccount(available: 1, credits: [Self.laterCredit], email: "main@example.com")]),
            .success([codexAccount(available: 1, credits: [], email: "other@example.com")]),
            .success([codexAccount(available: 1, credits: [Self.laterCredit], email: nil)]),
            .success([codexAccount(available: 1, credits: [], email: nil)]),
            .success([codexAccount(available: 1, credits: [Self.laterCredit], email: "main@example.com")]),
            .success([codexAccount(available: 1, credits: [], email: nil)]),
        ])
        let coordinator = makeCoordinator([codex])

        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts.first?.resetCredits == ResetCredits(availableCount: 1, credits: []))

        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts.first?.resetCredits == ResetCredits(availableCount: 1, credits: []))

        await coordinator.refresh(detail: .full)
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts.first?.resetCredits == ResetCredits(availableCount: 1, credits: []))
    }

    /// The cache holds what a full read saw, so the first background poll after launch keeps it.
    @Test func backgroundReadKeepsCachedCreditDetails() async {
        let cache = FakeSnapshotCache(Snapshot(
            accounts: [codexAccount(available: 1, credits: [Self.laterCredit])], takenAt: Self.now))
        let codex = FakeUsageProvider(agent: .codex, results: [.success([codexAccount(available: 1, credits: [])])])
        let coordinator = makeCoordinator([codex], cache: cache)

        await coordinator.loadCached()
        await coordinator.refresh(detail: .background)
        #expect(coordinator.snapshot.accounts.first?.resetCredits
            == ResetCredits(availableCount: 1, credits: [Self.laterCredit]))
        #expect(await cache.saved.last?.accounts.first?.resetCredits?.credits == [Self.laterCredit])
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

    /// A loop started after `stop()` waits for the stopped loop's refresh, so its own first refresh
    /// doesn't find the provider busy.
    @Test func startAfterStopWaitsForTheStoppedLoopsRefresh() async {
        let gate = FetchGate()
        let claude = FakeUsageProvider(agent: .claudeCode, results: [.success([account(.claudeCode, "one")])], gate: gate)
        let sleeper = FakeSleeper()
        let coordinator = makeCoordinator([claude], sleeper: sleeper)

        coordinator.start(interval: .thirty)
        await gate.arrivals.wait(for: 1)
        coordinator.stop()
        coordinator.start(interval: .sixty)
        // Gives a loop that doesn't wait the chance to refresh, find Claude busy and sleep.
        for _ in 0..<20 { await Task.yield() }
        gate.open()

        await sleeper.sleeps.wait(for: 1)
        #expect(await claude.callCount == 2)
        #expect(sleeper.durations == [.seconds(60)])
        coordinator.stop()
        await sleeper.cancellations.wait(for: 1)
    }
}
