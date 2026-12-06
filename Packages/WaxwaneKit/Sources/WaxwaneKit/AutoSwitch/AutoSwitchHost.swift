import Foundation
import Observation
import Synchronization

/// Runs `cswap auto --json` while auto-switch is enabled and not blocked, turning its events into
/// notifications and restarting it with backoff when it exits unexpectedly.
///
/// The running child's pid is kept in `pidFile`, so a later launch can stop it if Waxwane dies
/// without stopping it (see `OrphanedEngineReaper`).
@MainActor @Observable
public final class AutoSwitchHost {
    public enum State: Equatable, Sendable {
        case off
        case blocked(reason: String)
        case starting
        case running
        case stopped(reason: String)
    }

    /// Spawn attempts allowed in a row before giving up.
    static let maxConsecutiveFailures = 5
    /// A run at least this long resets the backoff.
    static let healthyRunDuration: TimeInterval = 60

    public private(set) var state: State = .off

    private let spawner: any ProcessSpawning
    private let locator: any ExecutableLocating
    private let notifier: any Notifying
    private let pidFile: AutoSwitchPIDFile?
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let outputGrace: Duration
    private let reapOrphans: @Sendable () async -> Void
    private let onSwitch: @MainActor () -> Void

    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var blockReason: String?
    @ObservationIgnored private var deduper = ErrorDeduper()
    /// Bumped whenever the running child is given up, so its supervisor stops touching the host.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var supervisor: Task<Void, Never>?
    @ObservationIgnored private var child: (any SpawnedProcess)?
    /// Ends once the child most recently terminated by `halt()` has exited. A new child is only
    /// spawned after this, so two `cswap auto` engines never run at once.
    @ObservationIgnored private var lastHaltedChildExit: Task<Void, Never>?
    /// The child `lastHaltedChildExit` waits for, until its exit has been seen.
    @ObservationIgnored private var lastHaltedChild: (any SpawnedProcess)?
    /// Counts halted children, so a halted child's exit forgets that child only, not a later one.
    @ObservationIgnored private var haltedChildren = 0
    /// Ends once every supervisor `halt()` has given up, and each halted child has exited.
    @ObservationIgnored private var retiredWork: Task<Void, Never>?
    /// The one-time `reapOrphans`, which every spawn waits for.
    @ObservationIgnored private var orphanReap: Task<Void, Never>?

    /// - Parameters:
    ///   - pidFile: Where to record the running child's pid; nil records nothing.
    ///   - sleep: Waits out the backoff between restarts.
    ///   - outputGrace: How long the child's output may stay open after it exits, as when a grandchild
    ///     holds it, before the host stops reading and treats the exit as final.
    ///   - reapOrphans: Stops any `cswap auto` an earlier Waxwane left running. It runs once, at
    ///     `prepareForLaunch()` or before the first spawn, whichever comes first; the spawn waits for it.
    public init(
        spawner: any ProcessSpawning,
        locator: any ExecutableLocating,
        notifier: any Notifying,
        pidFile: AutoSwitchPIDFile? = nil,
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        outputGrace: Duration = .seconds(2),
        reapOrphans: @escaping @Sendable () async -> Void = {},
        onSwitch: @escaping @MainActor () -> Void
    ) {
        self.spawner = spawner
        self.locator = locator
        self.notifier = notifier
        self.pidFile = pidFile
        self.now = now
        self.sleep = sleep
        self.outputGrace = outputGrace
        self.reapOrphans = reapOrphans
        self.onSwitch = onSwitch
    }

    public func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        apply()
    }

    /// Blocks auto-switch for `reason` (for example, another auto-switcher is running), or unblocks it with nil.
    public func setBlocked(_ reason: String?) {
        guard reason != blockReason else { return }
        blockReason = reason
        apply()
    }

    /// Stops any `cswap auto` an earlier Waxwane left running, whether or not this launch spawns one,
    /// since an orphan keeps switching accounts on its own. Returns once that one-time reap is done.
    public func prepareForLaunch() async {
        await reapOrphansOnce()
    }

    /// Starts `cswap auto` afresh with a cleared failure count; does nothing while off or blocked.
    public func restart() {
        guard enabled, blockReason == nil else { return }
        launch()
    }

    /// Called only when `enabled` or `blockReason` changed, so a child is never already running
    /// when this launches one.
    private func apply() {
        if !enabled {
            halt()
            state = .off
        } else if let blockReason {
            halt()
            state = .blocked(reason: blockReason)
        } else {
            launch()
        }
    }

    private func launch() {
        halt()
        state = .starting
        let generation = self.generation
        let previousExit = lastHaltedChildExit
        supervisor = Task { [weak self] in
            // A child stopping gracefully can outlive SIGTERM by a couple of seconds.
            await previousExit?.value
            await self?.supervise(generation: generation)
        }
    }

    /// Terminates the child and stops its supervisor from retrying or changing state.
    private func halt() {
        generation += 1
        let retired = supervisor
        retired?.cancel()
        supervisor = nil
        var childExit: Task<Void, Never>?
        if let child {
            child.terminate()
            self.child = nil
            // Unstructured, so cancelling a supervisor that waits on it doesn't cut the wait short.
            // While this child is exiting no other child exists, so there's never an earlier exit to wait for.
            let pidFile = pidFile
            haltedChildren += 1
            let halted = haltedChildren
            childExit = Task { [weak self] in
                _ = await child.waitForExit()
                pidFile?.clear(child.processIdentifier)
                if let self, self.haltedChildren == halted { self.lastHaltedChild = nil }
            }
            lastHaltedChildExit = childExit
            lastHaltedChild = child
        }
        let earlier = retiredWork
        retiredWork = Task {
            await earlier?.value
            await retired?.value
            await childExit?.value
        }
    }

    /// For quitting: turns auto-switch off and blocks for up to `timeout` while the child exits, along
    /// with any child halted earlier that is still exiting, so their pidfile records can be removed. A
    /// child still running after that keeps its record, which the next launch checks.
    public func shutDownForTermination(waitingUpTo timeout: TimeInterval) {
        // One that has already exited is waited for no time at all.
        let children = [lastHaltedChild, child].compactMap { $0 }
        enabled = false
        halt()
        state = .off
        guard !children.isEmpty else { return }
        let exited = Mutex<[Int32]>([])
        let waits = DispatchGroup()
        // Off the main actor, which this blocks; a child's exit doesn't need it. `halt()`'s own wait,
        // which would clear the record, can't run until this returns.
        for child in children {
            waits.enter()
            Task.detached {
                _ = await child.waitForExit()
                exited.withLock { $0.append(child.processIdentifier) }
                waits.leave()
            }
        }
        _ = waits.wait(timeout: .now() + timeout)
        for pid in exited.withLock({ $0 }) {
            pidFile?.clear(pid)
        }
    }

    /// Whether a child terminated by a halt is still remembered as exiting.
    var remembersAHaltedChild: Bool { lastHaltedChild != nil }

    /// Returns once every supervisor given up so far has finished and every halted child has exited.
    /// Tests use it to check that nothing more happens after a halt.
    func waitForRetiredSupervisors() async {
        await retiredWork?.value
    }

    private func isCurrent(_ generation: Int) -> Bool {
        generation == self.generation
    }

    private func supervise(generation: Int) async {
        await reapOrphansOnce()
        var failures = 0
        while isCurrent(generation) {
            guard let executable = await locator.locate(.cswap) else {
                if isCurrent(generation) { state = .stopped(reason: "cswap not found") }
                return
            }
            guard isCurrent(generation) else { return }

            let process: any SpawnedProcess
            do {
                process = try spawner.spawn(Command(
                    executable: executable,
                    arguments: ["auto", "--json"],
                    environment: locator.childEnvironment))
            } catch {
                state = .stopped(reason: "Couldn't start cswap auto: \(userMessage(for: error))")
                return
            }
            child = process
            pidFile?.record(process.processIdentifier)
            state = .running
            let startedAt = now()

            let status = await handleEvents(from: process, generation: generation)
            // An exit the host asked for (disable, block or restart) is not a failure.
            guard isCurrent(generation) else { return }
            child = nil
            pidFile?.clear(process.processIdentifier)

            if now().timeIntervalSince(startedAt) >= Self.healthyRunDuration { failures = 0 }
            failures += 1
            guard failures < Self.maxConsecutiveFailures else {
                state = .stopped(reason: "cswap auto exited with status \(status)")
                return
            }
            state = .starting
            do {
                // 1, 2, 4 then 8 seconds.
                try await sleep(.seconds(1 << (failures - 1)))
            } catch {
                return
            }
        }
    }

    /// Runs `reapOrphans` the first time it's called; every call returns once that run has finished.
    private func reapOrphansOnce() async {
        if orphanReap == nil {
            let reapOrphans = reapOrphans
            orphanReap = Task { await reapOrphans() }
        }
        await orphanReap?.value
    }

    /// Handles the child's events until it exits, and returns its exit status.
    ///
    /// Output normally ends as the child exits. Output still open `outputGrace` after the exit is held
    /// by a grandchild, and is abandoned so the exit isn't missed.
    private func handleEvents(from process: any SpawnedProcess, generation: Int) async -> Int32 {
        let events = Task { [weak self] in
            for await line in process.stdoutLines {
                guard let self, self.isCurrent(generation) else { return }
                if let event = AutoSwitchEvent.decode(line: line) { await self.handle(event) }
            }
        }
        let status = await process.waitForExit()
        let outputGrace = outputGrace
        let abandon = Task {
            guard (try? await Task.sleep(for: outputGrace)) != nil else { return }
            events.cancel()
        }
        await events.value
        abandon.cancel()
        return status
    }

    private func handle(_ event: AutoSwitchEvent) async {
        switch event {
        case .switched(_, _, let toNumber, let toEmail, let dryRun):
            guard !dryRun else { return }
            onSwitch()
            await notifier.post(title: "Auto-switched account", body: Self.switchBody(toNumber: toNumber, toEmail: toEmail))
        case .quarantined(let number, let email, let reason):
            await notifier.post(
                title: "Account quarantined",
                body: Self.quarantineBody(number: number, email: email, reason: reason))
        case .allExhausted(let earliestResetAt):
            let body = earliestResetAt.map { "Every account has hit its limit. The earliest resets at \($0)." }
                ?? "Every account has hit its limit."
            await notifier.post(title: "All accounts exhausted", body: body)
        case .configWarning(let message):
            await notifier.post(title: "Configuration warning", body: message)
        case .error(let message):
            guard deduper.shouldSurface(message, at: now()) else { return }
            await notifier.post(title: "Auto-switch error", body: message)
        case .other:
            return
        }
    }

    private static func switchBody(toNumber: Int?, toEmail: String?) -> String {
        guard let toNumber else { return "Switched to another account" }
        return "Switched to account \(toNumber)" + (toEmail.map { " (\($0))" } ?? "")
    }

    private static func quarantineBody(number: Int?, email: String?, reason: String?) -> String {
        var account = number.map { "Account \($0)" } ?? "An account"
        if let email { account += " (\(email))" }
        guard let reason, !reason.isEmpty else { return "\(account) was quarantined." }
        return "\(account) was quarantined: \(reason)"
    }
}
