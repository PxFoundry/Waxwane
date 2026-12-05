import Foundation
import Observation

/// Runs `cswap auto --json` while auto-switch is enabled and not blocked, turning its events into
/// notifications and restarting it with backoff when it exits unexpectedly.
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
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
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

    public init(
        spawner: any ProcessSpawning,
        locator: any ExecutableLocating,
        notifier: any Notifying,
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onSwitch: @escaping @MainActor () -> Void
    ) {
        self.spawner = spawner
        self.locator = locator
        self.notifier = notifier
        self.now = now
        self.sleep = sleep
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
        supervisor?.cancel()
        supervisor = nil
        guard let child else { return }
        child.terminate()
        self.child = nil
        // Unstructured, so cancelling a supervisor that waits on it doesn't cut the wait short.
        // While this child is exiting no other child exists, so there's never an earlier exit to wait for.
        lastHaltedChildExit = Task { _ = await child.waitForExit() }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        generation == self.generation
    }

    private func supervise(generation: Int) async {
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
                state = .stopped(reason: "Couldn't start cswap auto: \(error.localizedDescription)")
                return
            }
            child = process
            state = .running
            let startedAt = now()

            for await line in process.stdoutLines {
                guard isCurrent(generation) else { break }
                if let event = AutoSwitchEvent.decode(line: line) { await handle(event) }
            }
            let status = await process.waitForExit()
            // An exit the host asked for (disable, block or restart) is not a failure.
            guard isCurrent(generation) else { return }
            child = nil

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
