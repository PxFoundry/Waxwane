import Foundation
import Synchronization
@testable import WaxwaneKit

/// Counts occurrences of an event and lets a test await the nth one.
///
/// Waiting also ends when the waiting task is cancelled, so an expectation that never comes true
/// fails at the suite's time limit instead of hanging the test run.
final class Occurrences: Sendable {
    private struct State {
        var count = 0
        var waiters: [UUID: (target: Int, continuation: CheckedContinuation<Void, Never>)] = [:]
        var cancelledEarly: Set<UUID> = []
    }

    private let state = Mutex(State())

    var count: Int { state.withLock { $0.count } }

    func record() {
        let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.count += 1
            let reached = state.waiters.filter { $0.value.target <= state.count }
            reached.keys.forEach { state.waiters[$0] = nil }
            return reached.values.map(\.continuation)
        }
        ready.forEach { $0.resume() }
    }

    /// Returns once `record()` has been called at least `target` times, or the task is cancelled.
    func wait(for target: Int) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = state.withLock { state -> Bool in
                    if state.count >= target || state.cancelledEarly.remove(id) != nil { return true }
                    state.waiters[id] = (target, continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
                if let waiter = state.waiters.removeValue(forKey: id) { return waiter.continuation }
                state.cancelledEarly.insert(id)
                return nil
            }
            continuation?.resume()
        }
        // A cancellation after the wait was already over leaves an id nothing will look for.
        state.withLock { _ = $0.cancelledEarly.remove(id) }
    }
}

/// Holds every fetch that passes through it until `open()` is called.
final class FetchGate: Sendable {
    private let opened = Occurrences()
    /// Recorded each time a fetch reaches the gate.
    let arrivals = Occurrences()

    func pass() async {
        arrivals.record()
        await opened.wait(for: 1)
    }

    func open() {
        opened.record()
    }
}

/// Returns queued results in order; the last result repeats once the queue is down to one.
actor FakeUsageProvider: UsageProvider {
    nonisolated let agent: Agent
    private var results: [Result<[Account], any Error>]
    private let gate: FetchGate?
    private(set) var details: [FetchDetail] = []

    init(agent: Agent, results: [Result<[Account], any Error>], gate: FetchGate? = nil) {
        self.agent = agent
        self.results = results
        self.gate = gate
    }

    var callCount: Int { details.count }

    func accounts(detail: FetchDetail) async throws -> [Account] {
        details.append(detail)
        let result = results.count > 1 ? results.removeFirst() : results.first ?? .success([])
        if let gate {
            await gate.pass()
            // Like `ProcessRunner`, a fetch cancelled while running fails rather than returning.
            try Task.checkCancellation()
        }
        return try result.get()
    }
}

/// With `firstSaveGate`, the first save waits at that gate before storing, while later saves store at
/// once, like a slow first write that a later one could overtake.
actor FakeSnapshotCache: SnapshotCaching {
    private var stored: Snapshot?
    private(set) var saved: [Snapshot] = []
    private let firstSaveGate: FetchGate?
    private var saveCalls = 0

    init(_ stored: Snapshot? = nil, firstSaveGate: FetchGate? = nil) {
        self.stored = stored
        self.firstSaveGate = firstSaveGate
    }

    func load() -> Snapshot? { stored }

    func save(_ s: Snapshot) async {
        saveCalls += 1
        if saveCalls == 1, let firstSaveGate { await firstSaveGate.pass() }
        saved.append(s)
        stored = s
    }
}

/// A stand-in for `Task.sleep` that records each requested duration and only ends by cancellation.
final class FakeSleeper: Sendable {
    private let recorded = Mutex<[Duration]>([])
    let sleeps = Occurrences()
    let cancellations = Occurrences()

    var durations: [Duration] { recorded.withLock { $0 } }

    func sleep(_ duration: Duration) async throws {
        recorded.withLock { $0.append(duration) }
        sleeps.record()
        // Nothing records on this instance, so only cancellation ends the wait.
        await Occurrences().wait(for: 1)
        cancellations.record()
        throw CancellationError()
    }
}
