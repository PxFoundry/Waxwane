import Foundation
import Synchronization
@testable import WaxwaneKit

/// A fake JSON-RPC peer: each request written to it is answered with the lines `respond` returns.
///
/// `initialize` is answered automatically unless `answersInitialize` is false.
/// Notifications (lines without an `id`) are recorded but not passed to `respond`.
final class ScriptedProcess: SpawnedProcess {
    let stdoutLines: AsyncStream<String>
    let processIdentifier: Int32 = 0
    private let output: AsyncStream<String>.Continuation
    private let exited: AsyncStream<Never>
    private let exit: AsyncStream<Never>.Continuation
    private let answersInitialize: Bool
    private let finishOnTerminate: Bool
    private let respond: @Sendable (_ method: String, _ id: Int) -> [String]
    private let state = Mutex(State())

    private struct State {
        var written: [String] = []
        var terminated = false
        var writeError: (any Error)?
    }

    init(
        answersInitialize: Bool = true,
        finishOnTerminate: Bool = true,
        respond: @escaping @Sendable (_ method: String, _ id: Int) -> [String] = { _, _ in [] }
    ) {
        (stdoutLines, output) = AsyncStream.makeStream(of: String.self)
        (exited, exit) = AsyncStream.makeStream(of: Never.self)
        self.answersInitialize = answersInitialize
        self.finishOnTerminate = finishOnTerminate
        self.respond = respond
    }

    /// Every line written to the peer, in order.
    var writtenLines: [String] { state.withLock { $0.written } }

    /// The written lines parsed as JSON objects.
    var writtenMessages: [[String: Any]] {
        writtenLines.compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    var terminated: Bool { state.withLock { $0.terminated } }

    /// Makes every later write throw `error`, as writing to a child that closed its stdin does.
    func failWrites(with error: any Error) {
        state.withLock { $0.writeError = error }
    }

    /// Prints `line` to stdout unprompted, such as a response that arrives late.
    func emit(_ line: String) {
        output.yield(line)
    }

    func writeLine(_ line: String) throws {
        if let error = state.withLock({ $0.writeError }) { throw error }
        state.withLock { $0.written.append(line) }
        guard
            let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            let method = message["method"] as? String,
            let id = message["id"] as? Int
        else { return }
        let replies = method == "initialize" && answersInitialize
            ? [Self.result(id: id, #"{"userAgent":"codex/0.173.0"}"#)]
            : respond(method, id)
        for reply in replies { output.yield(reply) }
    }

    func terminate() {
        state.withLock { $0.terminated = true }
        if finishOnTerminate { simulateExit() }
    }

    /// Ends stdout as if the child had exited on its own.
    func simulateExit() {
        output.finish()
        exit.finish()
    }

    func waitForExit() async -> Int32 {
        for await _ in exited {}
        return 0
    }

    /// A JSON-RPC success response carrying `json` as its result.
    static func result(id: Int, _ json: String) -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"result":\#(json)}"#
    }
}

/// Hands out one prepared process and records the commands it was asked to spawn.
final class FakeSpawner: ProcessSpawning {
    private let process: any SpawnedProcess
    private let recorded = Mutex<[Command]>([])

    init(_ process: any SpawnedProcess) {
        self.process = process
    }

    var commands: [Command] { recorded.withLock { $0 } }

    func spawn(_ command: Command) throws -> any SpawnedProcess {
        recorded.withLock { $0.append(command) }
        return process
    }
}
