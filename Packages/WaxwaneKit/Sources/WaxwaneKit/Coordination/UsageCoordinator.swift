import Foundation
import Observation

/// Owns the current snapshot: shows the cache at launch, refreshes every provider concurrently and
/// keeps each agent's last good accounts when its provider fails.
///
/// Freshness is tracked per agent, so cached or failing data is never presented as fresh because
/// another agent's provider succeeded.
@MainActor @Observable
public final class UsageCoordinator {
    public private(set) var snapshot: Snapshot = .empty
    public private(set) var providerErrors: [Agent: WaxwaneError] = [:]
    /// When any provider last succeeded.
    public private(set) var lastLiveUpdate: Date?
    /// When each agent's accounts on show were read: from the cache until its provider succeeds.
    /// An agent is absent when none of its accounts holds a live reading (none on show, or only
    /// session-log or failed readings).
    public private(set) var updatedAt: [Agent: Date] = [:]
    /// The agents whose accounts on show still come from the cache.
    public private(set) var cachedAgents: Set<Agent> = []

    public var isShowingCachedSnapshot: Bool { !cachedAgents.isEmpty }

    /// The age of the data on show: the earliest reading among the agents with accounts on show.
    public var oldestUpdate: Date? {
        let shown = Set(snapshot.accounts.map(\.agent))
        return updatedAt.filter { shown.contains($0.key) }.values.min()
    }

    private let providers: [any UsageProvider]
    private let cache: any SnapshotCaching
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    /// A request this soon after a fetch at least as detailed started is served by that fetch: they came
    /// at the same moment, as the two triggers of one panel opening do, so the fetch can't predate it.
    nonisolated static let sameMoment: TimeInterval = 0.25

    private struct Fetch {
        var detail: FetchDetail
        var startedAt: Date

        /// Whether this fetch answers a request for `requested` made at `date`.
        func serves(_ requested: FetchDetail, at date: Date) -> Bool {
            (detail == .full || requested == .background)
                && date.timeIntervalSince(startedAt) < UsageCoordinator.sameMoment
        }
    }

    /// Called with each agent's accounts as a provider returns them, after the snapshot shows them.
    /// Not called for the cache or a failed read.
    @ObservationIgnored public var onAccountsRead: (@MainActor (Agent, [Account]) -> Void)?

    @ObservationIgnored private var inFlight: [Agent: Fetch] = [:]
    /// Agents a refresh asked for while they were fetching, with the detail asked for. That fetch may
    /// predate what prompted the request, such as a user action, so each is fetched once more after it.
    @ObservationIgnored private var refetch: [Agent: FetchDetail] = [:]
    /// Agents whose provider has succeeded at least once; the cache never replaces their accounts.
    @ObservationIgnored private var liveAgents: Set<Agent> = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// The loop `stop()` cancelled, whose refresh may still be in flight. The next loop waits for it.
    @ObservationIgnored private var stoppedLoop: Task<Void, Never>?
    /// The most recent cache save; each save waits for the one before it.
    @ObservationIgnored private var lastSave: Task<Void, Never>?

    public init(
        providers: [any UsageProvider],
        cache: any SnapshotCaching,
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.providers = providers
        self.cache = cache
        self.now = now
        self.sleep = sleep
    }

    /// Shows the cached accounts of each agent that hasn't read live yet, aged by when they were read.
    public func loadCached() async {
        guard let cached = await cache.load() else { return }
        let agents = Agent.allCases.filter { agent in
            !liveAgents.contains(agent) && cached.accounts.contains { $0.agent == agent }
        }
        guard !agents.isEmpty else { return }
        var accounts = snapshot.accounts
        for agent in agents {
            let cachedAccounts = cached.accounts.filter { $0.agent == agent }
            accounts = Self.replacing(agent, with: cachedAccounts, in: accounts)
            cachedAgents.insert(agent)
            updatedAt[agent] = Self.freshness(of: cachedAccounts, readAt: cached.updatedAt[agent] ?? cached.takenAt)
        }
        snapshot = Snapshot(
            accounts: accounts, takenAt: liveAgents.isEmpty ? cached.takenAt : snapshot.takenAt, updatedAt: updatedAt)
    }

    /// Fetches every provider that is not already fetching, applying each result as it arrives, and
    /// returns once those fetches finish.
    ///
    /// A provider still busy from an earlier call isn't waited for. Instead, the call fetching it fetches
    /// it once more when it finishes, at the strongest detail asked for meanwhile, so the result doesn't
    /// predate this request; unless the busy fetch is at least as detailed and started just now (see
    /// `sameMoment`).
    ///
    /// - Parameter afterChange: The accounts have just changed, as after a user action, an
    ///   auto-switch or an added account. A busy provider is then always fetched again, since a fetch
    ///   that started even a moment ago may predate the change.
    public func refresh(detail: FetchDetail, afterChange: Bool = false) async {
        let requestedAt = now()
        for (agent, fetch) in inFlight where afterChange || !fetch.serves(detail, at: requestedAt) {
            refetch[agent] = refetch[agent] == .full ? .full : detail
        }
        let due = providers.filter { inFlight[$0.agent] == nil }
        guard !due.isEmpty else { return }

        var anySucceeded = false
        await withTaskGroup(of: FetchResult.self) { group in
            for provider in due {
                startFetch(provider, detail: detail, in: &group)
            }
            for await (agent, fetched, result) in group {
                if apply(result, for: agent, detail: fetched) { anySucceeded = true }
                // A cancelled refresh leaves the request for the agent's next fetch.
                if !Task.isCancelled, let again = refetch[agent],
                    let provider = providers.first(where: { $0.agent == agent })
                {
                    startFetch(provider, detail: again, in: &group)
                } else {
                    inFlight[agent] = nil
                }
            }
        }
        if anySucceeded { await persist() }
    }

    private typealias FetchResult = (Agent, FetchDetail, Result<[Account], any Error>)

    private func startFetch(
        _ provider: any UsageProvider, detail: FetchDetail,
        in group: inout TaskGroup<FetchResult>
    ) {
        inFlight[provider.agent] = Fetch(detail: detail, startedAt: now())
        // A fetch starting now answers any earlier request for its agent.
        refetch[provider.agent] = nil
        Self.addFetch(provider, detail: detail, to: &group)
    }

    private static func addFetch(
        _ provider: any UsageProvider, detail: FetchDetail,
        to group: inout TaskGroup<FetchResult>
    ) {
        group.addTask {
            do {
                return (provider.agent, detail, .success(try await provider.accounts(detail: detail)))
            } catch {
                return (provider.agent, detail, .failure(error))
            }
        }
    }

    /// Saves the snapshot once any save still in progress has finished. Each save writes the snapshot
    /// as it is when its turn comes, so the cache never goes back to an older one.
    private func persist() async {
        let previous = lastSave
        let save = Task { [cache] in
            await previous?.value
            await cache.save(self.snapshot)
        }
        lastSave = save
        await save.value
    }

    /// Refreshes in the background now and then every `interval`, replacing any running loop.
    ///
    /// A refresh the replaced or stopped loop has in flight finishes rather than being cancelled, and
    /// this loop's first refresh waits for it, so it doesn't find that provider busy.
    public func start(interval: RefreshInterval) {
        let previous = loop ?? stoppedLoop
        previous?.cancel()
        stoppedLoop = nil
        let sleep = self.sleep
        loop = Task { [weak self] in
            await previous?.value
            while !Task.isCancelled {
                // Scoped so the loop holds the coordinator only while refreshing, never while sleeping.
                do {
                    guard let self else { return }
                    // Unstructured, so cancelling the loop interrupts only its sleep, never a refresh.
                    await Task { await self.refresh(detail: .background) }.value
                }
                do {
                    try Task.checkCancellation()
                    try await sleep(.seconds(interval.rawValue))
                } catch {
                    return
                }
            }
        }
    }

    /// Stops the loop. A refresh it has in flight finishes.
    public func stop() {
        guard let loop else { return }
        loop.cancel()
        stoppedLoop = loop
        self.loop = nil
    }

    /// Restarts a running loop with the new interval; does nothing while stopped.
    public func setInterval(_ interval: RefreshInterval) {
        guard loop != nil else { return }
        start(interval: interval)
    }

    /// Returns whether the result was a success.
    private func apply(_ result: Result<[Account], any Error>, for agent: Agent, detail: FetchDetail) -> Bool {
        switch result {
        case .success(var accounts):
            let takenAt = now()
            if detail == .background {
                accounts = Self.keepingCreditDetails(of: snapshot.accounts, in: accounts, now: takenAt)
            }
            liveAgents.insert(agent)
            cachedAgents.remove(agent)
            updatedAt[agent] = Self.freshness(of: accounts, readAt: takenAt)
            snapshot = Snapshot(
                accounts: Self.replacing(agent, with: accounts, in: snapshot.accounts),
                takenAt: takenAt,
                updatedAt: updatedAt)
            providerErrors[agent] = nil
            lastLiveUpdate = takenAt
            onAccountsRead?(agent, accounts)
            return true
        case .failure(let error):
            // A fetch cancelled with the refresh that asked for it says nothing about the provider's health.
            guard !(error is CancellationError) else { return false }
            providerErrors[agent] = error as? WaxwaneError
                ?? .commandFailed(command: agent.rawValue, message: String(describing: error))
            return false
        }
    }

    /// `accounts` in place of the agent's, keeping Claude's accounts before Codex's.
    private static func replacing(_ agent: Agent, with accounts: [Account], in current: [Account]) -> [Account] {
        Agent.allCases.flatMap { other in
            other == agent ? accounts : current.filter { $0.agent == other }
        }
    }

    /// `accounts`, where a background read left out the details of credits still available, with the
    /// details the same account had before (from a full read, or the cache of one), less any expired.
    /// Background polls ask Codex to leave the details out (spec §7.3), and only a full read replaces them.
    ///
    /// An account id names a home, such as `codex:main`, which can sign in to another login, so details
    /// are carried only when both readings name the same email.
    ///
    /// At most `availableCount` credits are carried. When the count has dropped, the credit used was
    /// most likely the one expiring soonest, so those expiring latest are kept.
    private static func keepingCreditDetails(
        of previous: [Account], in accounts: [Account], now: Date
    ) -> [Account] {
        accounts.map { account in
            guard let credits = account.resetCredits, credits.availableCount > 0, credits.credits.isEmpty,
                  let email = account.email?.lowercased(),
                  let earlierAccount = previous.first(where: { $0.id == account.id }),
                  earlierAccount.email?.lowercased() == email,
                  let earlier = earlierAccount.resetCredits?.credits
            else { return account }
            var kept = account
            kept.resetCredits?.credits = Self.latestExpiring(
                credits.availableCount, of: earlier.filter { credit in credit.expiresAt.map { $0 > now } ?? true })
            return kept
        }
    }

    /// The `count` credits that expire latest, one with no expiry counting as latest, in their order.
    private static func latestExpiring(_ count: Int, of credits: [ResetCredit]) -> [ResetCredit] {
        guard credits.count > count else { return credits }
        let latestFirst = credits.indices.sorted { a, b in
            (credits[a].expiresAt ?? .distantFuture) > (credits[b].expiresAt ?? .distantFuture)
        }
        let kept = Set(latestFirst.prefix(count))
        return credits.indices.filter(kept.contains).map { credits[$0] }
    }

    /// `date`, if any of the accounts holds a live reading; session-log and failed readings don't.
    private static func freshness(of accounts: [Account], readAt date: Date) -> Date? {
        accounts.contains(where: \.isLiveReading) ? date : nil
    }
}
