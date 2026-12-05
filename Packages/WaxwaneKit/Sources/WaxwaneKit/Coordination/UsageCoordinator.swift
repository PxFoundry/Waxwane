import Foundation
import Observation

/// Owns the current snapshot: shows the cache at launch, refreshes every provider concurrently and
/// keeps each agent's last good accounts when its provider fails.
@MainActor @Observable
public final class UsageCoordinator {
    public private(set) var snapshot: Snapshot = .empty
    public private(set) var isShowingCachedSnapshot = false
    public private(set) var providerErrors: [Agent: WaxwaneError] = [:]
    /// When any provider last succeeded.
    public private(set) var lastLiveUpdate: Date?
    /// When each provider last succeeded; a provider that never has is absent.
    private var liveUpdates: [Agent: Date] = [:]

    /// The age of the data on show: the earliest of each provider's last success, counting only
    /// providers that have succeeded at least once.
    public var oldestLiveUpdate: Date? { liveUpdates.values.min() }

    private let providers: [any UsageProvider]
    private let cache: any SnapshotCaching
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var inFlight: Set<Agent> = []
    @ObservationIgnored private var loop: Task<Void, Never>?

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

    /// Shows the cached snapshot, unless live data has already arrived.
    public func loadCached() async {
        guard let cached = await cache.load(), liveUpdates.isEmpty else { return }
        snapshot = cached
        isShowingCachedSnapshot = true
    }

    /// Fetches every provider that is not already fetching, applying each result as it arrives.
    /// Returns once those fetches finish; a provider still busy from an earlier call is skipped.
    public func refresh(detail: FetchDetail) async {
        let due = providers.filter { !inFlight.contains($0.agent) }
        guard !due.isEmpty else { return }
        inFlight.formUnion(due.map(\.agent))

        var anySucceeded = false
        await withTaskGroup(of: (Agent, Result<[Account], any Error>).self) { group in
            for provider in due {
                group.addTask {
                    do {
                        return (provider.agent, .success(try await provider.accounts(detail: detail)))
                    } catch {
                        return (provider.agent, .failure(error))
                    }
                }
            }
            for await (agent, result) in group {
                inFlight.remove(agent)
                if apply(result, for: agent) { anySucceeded = true }
            }
        }
        if anySucceeded { await cache.save(snapshot) }
    }

    /// Refreshes in the background now and then every `interval`, replacing any running loop.
    ///
    /// A refresh the replaced loop has in flight finishes rather than being cancelled, and this
    /// loop's first refresh waits for it, so that refresh isn't skipped as busy.
    public func start(interval: RefreshInterval) {
        let previous = loop
        previous?.cancel()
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

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Restarts a running loop with the new interval; does nothing while stopped.
    public func setInterval(_ interval: RefreshInterval) {
        guard loop != nil else { return }
        start(interval: interval)
    }

    /// Returns whether the result was a success.
    private func apply(_ result: Result<[Account], any Error>, for agent: Agent) -> Bool {
        switch result {
        case .success(let accounts):
            let takenAt = now()
            snapshot = Snapshot(
                accounts: Agent.allCases.flatMap { other in
                    other == agent ? accounts : snapshot.accounts.filter { $0.agent == other }
                },
                takenAt: takenAt
            )
            providerErrors[agent] = nil
            isShowingCachedSnapshot = false
            lastLiveUpdate = takenAt
            liveUpdates[agent] = takenAt
            return true
        case .failure(let error):
            // A fetch cut short by `stop()` says nothing about the provider's health.
            guard !(error is CancellationError) else { return false }
            providerErrors[agent] = error as? WaxwaneError
                ?? .commandFailed(command: agent.rawValue, message: String(describing: error))
            return false
        }
    }
}
