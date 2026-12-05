import Foundation
import Synchronization
@testable import WaxwaneKit

/// A `cswap auto` stand-in: emits scripted stdout lines and exits with a scripted status.
///
/// Created with an `exitCode`, it prints `lines` and exits at once. Without one it keeps running
/// until the test calls `exit(_:)` or the host calls `terminate()`; `emit(_:)` prints more lines.
final class FakeAutoProcess: SpawnedProcess {
    /// The status `terminate()` exits with, as for SIGTERM.
    static let terminatedStatus: Int32 = 143

    let stdoutLines: AsyncStream<String>
    private let output: AsyncStream<String>.Continuation
    private let exited = Occurrences()
    private let state = Mutex(State())

    private struct State {
        var exitCode: Int32?
        var terminated = false
    }

    init(lines: [String] = [], exitCode: Int32? = nil) {
        (stdoutLines, output) = AsyncStream.makeStream(of: String.self)
        for line in lines { output.yield(line) }
        if let exitCode { exit(exitCode) }
    }

    var terminated: Bool { state.withLock { $0.terminated } }

    func emit(_ line: String) {
        output.yield(line)
    }

    /// Closes stdout and exits with `code`; later exits are ignored.
    func exit(_ code: Int32) {
        let first = state.withLock { state -> Bool in
            guard state.exitCode == nil else { return false }
            state.exitCode = code
            return true
        }
        guard first else { return }
        output.finish()
        exited.record()
    }

    func writeLine(_ line: String) throws {}

    func terminate() {
        state.withLock { $0.terminated = true }
        exit(Self.terminatedStatus)
    }

    func waitForExit() async -> Int32 {
        await exited.wait(for: 1)
        return state.withLock { $0.exitCode } ?? -1
    }
}

/// Hands out a fresh `FakeAutoProcess` per spawn, made by `make(spawnIndex)`, and records each spawn.
final class FakeAutoSpawner: ProcessSpawning {
    private let make: @Sendable (Int) -> FakeAutoProcess
    private let recorded = Mutex<(commands: [Command], processes: [FakeAutoProcess])>(([], []))
    let spawns = Occurrences()

    init(_ make: @escaping @Sendable (Int) -> FakeAutoProcess = { _ in FakeAutoProcess() }) {
        self.make = make
    }

    var commands: [Command] { recorded.withLock { $0.commands } }
    var processes: [FakeAutoProcess] { recorded.withLock { $0.processes } }

    func spawn(_ command: Command) throws -> any SpawnedProcess {
        let process = recorded.withLock { recorded in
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
