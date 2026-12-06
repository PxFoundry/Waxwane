import Foundation
import Synchronization
@testable import WaxwaneKit

/// A `cswap auto` stand-in: emits scripted stdout lines and exits with a scripted status.
///
/// Created with an `exitCode`, it prints `lines` and exits at once. Without one it keeps running
/// until the test calls `exit(_:)` or the host calls `terminate()`; `emit(_:)` prints more lines.
/// With `exitsOnTerminate` false, `terminate()` only asks: the process keeps running until `exit(_:)`,
/// like a child that shuts down slowly on SIGTERM.
final class FakeAutoProcess: SpawnedProcess {
    /// The status `terminate()` exits with, as for SIGTERM.
    static let terminatedStatus: Int32 = 143

    let stdoutLines: AsyncStream<String>
    let processIdentifier: Int32
    private let output: AsyncStream<String>.Continuation
    private let exited = Occurrences()
    private let exitsOnTerminate: Bool
    private let state = Mutex(State())

    private struct State {
        var exitCode: Int32?
        var terminated = false
    }

    init(lines: [String] = [], exitCode: Int32? = nil, exitsOnTerminate: Bool = true, processIdentifier: Int32 = 4242) {
        (stdoutLines, output) = AsyncStream.makeStream(of: String.self)
        self.processIdentifier = processIdentifier
        self.exitsOnTerminate = exitsOnTerminate
        for line in lines { output.yield(line) }
        if let exitCode { exit(exitCode) }
    }

    var terminated: Bool { state.withLock { $0.terminated } }
    var hasExited: Bool { state.withLock { $0.exitCode != nil } }

    func emit(_ line: String) {
        output.yield(line)
    }

    /// Exits with `code`, closing stdout unless `closingOutput` is false, as when a grandchild holds it
    /// open; later exits are ignored.
    func exit(_ code: Int32, closingOutput: Bool = true) {
        let first = state.withLock { state -> Bool in
            guard state.exitCode == nil else { return false }
            state.exitCode = code
            return true
        }
        guard first else { return }
        if closingOutput { output.finish() }
        exited.record()
    }

    func writeLine(_ line: String) throws {}

    func terminate() {
        state.withLock { $0.terminated = true }
        if exitsOnTerminate { exit(Self.terminatedStatus) }
    }

    func waitForExit() async -> Int32 {
        await exited.wait(for: 1)
        return state.withLock { $0.exitCode } ?? -1
    }
}

/// Hands out a fresh `FakeAutoProcess` per spawn, made by `make(spawnIndex)`, and records each spawn.
/// With a `spawnError`, every spawn records its command and then throws it instead.
final class FakeAutoSpawner: ProcessSpawning {
    private let make: @Sendable (Int) -> FakeAutoProcess
    private let spawnError: WaxwaneError?
    private let recorded = Mutex<(commands: [Command], processes: [FakeAutoProcess], overlaps: Int)>(([], [], 0))
    let spawns = Occurrences()

    init(
        spawnError: WaxwaneError? = nil,
        _ make: @escaping @Sendable (Int) -> FakeAutoProcess = { FakeAutoProcess(processIdentifier: 1000 + Int32($0)) }
    ) {
        self.spawnError = spawnError
        self.make = make
    }

    var commands: [Command] { recorded.withLock { $0.commands } }
    var processes: [FakeAutoProcess] { recorded.withLock { $0.processes } }
    /// Spawns made while an earlier process had not yet exited.
    var overlappingSpawns: Int { recorded.withLock { $0.overlaps } }

    func spawn(_ command: Command) throws -> any SpawnedProcess {
        if let spawnError {
            recorded.withLock { $0.commands.append(command) }
            throw spawnError
        }
        let process = recorded.withLock { recorded in
            if recorded.processes.contains(where: { !$0.hasExited }) { recorded.overlaps += 1 }
            let process = make(recorded.processes.count)
            recorded.commands.append(command)
            recorded.processes.append(process)
            return process
        }
        spawns.record()
        return process
    }
}

/// Records every notification posted.
final class RecordingNotifier: Notifying {
    struct Note: Equatable, Sendable {
        var title: String
        var body: String
    }

    private let recorded = Mutex<[Note]>([])
    let posts = Occurrences()

    var notes: [Note] { recorded.withLock { $0 } }

    func post(title: String, body: String) async {
        recorded.withLock { $0.append(Note(title: title, body: body)) }
        posts.record()
    }
}

/// A `sleep` that records each requested duration and returns at once.
final class InstantSleeper: Sendable {
    private let recorded = Mutex<[Duration]>([])

    var durations: [Duration] { recorded.withLock { $0 } }

    func sleep(_ duration: Duration) async throws {
        recorded.withLock { $0.append(duration) }
    }
}

/// A `sleep` that records each requested duration and returns only once the test calls `release()`,
/// even if the sleeping task is cancelled, like a sleep that was already finishing.
final class GatedSleeper: Sendable {
    private let recorded = Mutex<[Duration]>([])
    private let gate = Occurrences()
    let sleeps = Occurrences()
    let wakes = Occurrences()

    var durations: [Duration] { recorded.withLock { $0 } }

    func sleep(_ duration: Duration) async throws {
        recorded.withLock { $0.append(duration) }
        sleeps.record()
        // Unstructured, so cancelling the sleeper's task doesn't end the wait.
        let gate = gate
        await Task { await gate.wait(for: 1) }.value
        wakes.record()
    }

    func release() {
        gate.record()
    }
}

/// A clock that only moves when the test advances it.
final class ManualClock: Sendable {
    private let current: Mutex<Date>

    init(_ start: Date = Date(timeIntervalSince1970: 1_796_000_000)) {
        current = Mutex(start)
    }

    func now() -> Date { current.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
        current.withLock { $0.addTimeInterval(seconds) }
    }
}

/// Gives every pid the start time `pid` seconds after a fixed moment, so pidfiles can be written for
/// fake children without looking at real processes. Never signals anything.
struct FakeStartTimes: ProcessInspecting {
    static func startTime(of pid: pid_t) -> ProcessStartTime {
        ProcessStartTime(seconds: 1_796_000_000 + Int64(pid), microseconds: 250)
    }

    func isAlive(_ pid: pid_t) -> Bool { true }
    func startTime(of pid: pid_t) -> ProcessStartTime? { Self.startTime(of: pid) }
    func commandLine(of pid: pid_t) -> (executable: String, arguments: [String])? { nil }
    func parent(of pid: pid_t) -> pid_t? { nil }
    func signal(_ pid: pid_t, _ signal: Int32) {}
}
