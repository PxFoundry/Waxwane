import Foundation

/// Keeps a second Waxwane from running alongside the first: it would start a second `cswap auto`
/// (spec D1), overwrite the first one's pidfile, and its launch sweep could delete a Codex home the
/// first is signing in to.
///
/// An exclusive `flock` on a file in Waxwane's data root, held until the lock is released or the
/// process ends. The system drops it with the process however it ends, so a crash leaves nothing stale.
public final class InstanceLock: Sendable, Equatable {
    public enum Acquisition: Sendable, Equatable {
        case acquired(InstanceLock)
        /// Another Waxwane holds the lock.
        case heldByAnotherInstance

        public var lock: InstanceLock? {
            if case .acquired(let lock) = self { lock } else { nil }
        }
    }

    /// Open with close-on-exec, so a child such as `cswap auto` never holds the lock after Waxwane.
    let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    /// Takes the lock at `url`, creating the file if needed, without waiting for it.
    /// - Throws: `WaxwaneError.commandFailed` when the file can't be opened or locked for another reason.
    public static func acquire(at url: URL) throws -> Acquisition {
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw failure("open", errno: errno) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(descriptor)
            if error == EWOULDBLOCK { return .heldByAnotherInstance }
            throw failure("flock", errno: error)
        }
        return .acquired(InstanceLock(descriptor: descriptor))
    }

    /// What a launching Waxwane does.
    public enum LaunchDecision: Sendable, Equatable {
        case proceed
        /// Another Waxwane is running: bring the one with this pid forward, if known, and exit.
        case handOver(activating: Int32?)
    }

    /// Decides from trying the lock and the pids of the other Waxwanes running.
    ///
    /// A held lock means another copy is running. A lock that couldn't be used says nothing either
    /// way, so Waxwane falls back to whether another copy is running, rather than running unguarded.
    public static func launchDecision(
        for result: Result<Acquisition, any Error>, otherInstances: [Int32]
    ) -> LaunchDecision {
        switch result {
        case .success(.acquired): .proceed
        case .success(.heldByAnotherInstance): .handOver(activating: otherInstances.first)
        case .failure: otherInstances.first.map { .handOver(activating: $0) } ?? .proceed
        }
    }

    /// Closing the descriptor releases the lock.
    deinit {
        close(descriptor)
    }

    public static func == (lhs: InstanceLock, rhs: InstanceLock) -> Bool {
        lhs === rhs
    }

    private static func failure(_ call: String, errno error: Int32) -> WaxwaneError {
        .commandFailed(command: "instance lock", message: "\(call): \(String(cString: strerror(error)))")
    }
}
