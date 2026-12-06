import Foundation
import Testing
@testable import WaxwaneKit

/// A second Waxwane would run a second `cswap auto` (spec D1) and could sweep the first one's Codex
/// sign-in, so only the first to take the lock runs. `flock` locks belong to each open of the file, so
/// a second acquire in this process stands in for a second Waxwane.
@Suite struct InstanceLockTests {
    private let temporary = TemporaryDirectories("waxwane-lock")

    @Test func secondAcquireFindsTheLockHeld() throws {
        let url = try temporary.make().appending(path: "instance.lock")

        let first = try InstanceLock.acquire(at: url)
        #expect(first.lock != nil)
        #expect(FileManager.default.fileExists(atPath: url.path))

        let second = try InstanceLock.acquire(at: url)
        #expect(second == .heldByAnotherInstance)
        withExtendedLifetime(first) {}
    }

    @Test func releasingTheLockLetsTheNextInstanceTakeIt() throws {
        let url = try temporary.make().appending(path: "instance.lock")

        do {
            // Checked through a Bool: an expectation's captured values can keep the lock alive after
            // this scope, until an autorelease pool drains.
            let acquired = try InstanceLock.acquire(at: url).lock != nil
            #expect(acquired)
        }

        let next = try InstanceLock.acquire(at: url).lock != nil
        #expect(next)
    }

    /// The lock's descriptor closes in children, so a `cswap auto` that outlives Waxwane can't keep
    /// the next Waxwane from starting.
    @Test func childProcessesDoNotInheritTheLock() throws {
        let url = try temporary.make().appending(path: "instance.lock")
        let lock = try #require(try InstanceLock.acquire(at: url).lock)
        #expect(fcntl(lock.descriptor, F_GETFD) & FD_CLOEXEC != 0)
    }

    // MARK: Launch decision

    /// Holding the lock, Waxwane runs, whatever else is running.
    @Test func acquiredLockProceeds() throws {
        let url = try temporary.make().appending(path: "instance.lock")
        let acquisition = try InstanceLock.acquire(at: url)
        #expect(InstanceLock.launchDecision(for: .success(acquisition), otherInstances: [42]) == .proceed)
    }

    /// A held lock hands over to the copy holding it, found among the others if it can be.
    @Test func heldLockHandsOver() {
        #expect(InstanceLock.launchDecision(for: .success(.heldByAnotherInstance), otherInstances: [42, 43])
            == .handOver(activating: 42))
        #expect(InstanceLock.launchDecision(for: .success(.heldByAnotherInstance), otherInstances: [])
            == .handOver(activating: nil))
    }

    /// A lock that can't be used says nothing either way, so another running copy decides it.
    @Test func unusableLockFallsBackToTheRunningCopies() {
        let failure = Result<InstanceLock.Acquisition, any Error>.failure(
            WaxwaneError.commandFailed(command: "instance lock", message: "open: Permission denied"))
        #expect(InstanceLock.launchDecision(for: failure, otherInstances: [42]) == .handOver(activating: 42))
        #expect(InstanceLock.launchDecision(for: failure, otherInstances: []) == .proceed)
    }

    @Test func aLockFileThatCannotBeOpenedThrows() throws {
        let url = temporary.path().appending(path: "missing/instance.lock")
        #expect(throws: WaxwaneError.self) { try InstanceLock.acquire(at: url) }
    }
}
