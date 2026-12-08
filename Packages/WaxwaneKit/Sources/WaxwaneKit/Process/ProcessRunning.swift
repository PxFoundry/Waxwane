import Foundation

/// A command to run as a child process.
///
/// `environment` is the child's complete environment; nothing is inherited from Waxwane. It has no
/// default, so every caller chooses one, normally starting from `ExecutableLocating.childEnvironment`.
public struct Command: Sendable, Equatable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var stdin: Data?
    /// Applies to `ProcessRunning.run`; a spawned process runs until it exits or is terminated.
    public var timeout: Duration
    /// Terminate and wait for the whole process group when a spawned process is closed.
    public var stopsProcessGroup: Bool

    public init(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String],
        stdin: Data? = nil,
        timeout: Duration = .seconds(30),
        stopsProcessGroup: Bool = false
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.stdin = stdin
        self.timeout = timeout
        self.stopsProcessGroup = stopsProcessGroup
    }
}

public struct ProcessResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
}

public protocol ProcessRunning: Sendable {
    /// Runs the command to completion. Throws `WaxwaneError.timeout` after terminating the child, and
    /// any processes it started, if it outlives `command.timeout`; cancelling the task terminates them too.
    func run(_ command: Command) async throws -> ProcessResult

    /// Like `run(_:)`, and also hands each line of stdout and stderr to `onOutputLine`, without its
    /// line ending, as it arrives. Calls never overlap.
    func run(_ command: Command, onOutputLine: @escaping @Sendable (String) -> Void) async throws -> ProcessResult
}

extension ProcessRunning {
    /// Delivers the output's lines once the command has finished, for runners that can't stream them.
    public func run(
        _ command: Command, onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult {
        let result = try await run(command)
        var splitter = LineSplitter()
        for data in [result.stdout, result.stderr] {
            splitter.append(data).forEach(onOutputLine)
            splitter.finish().map(onOutputLine)
        }
        return result
    }
}

/// A long-lived child process that is talked to line by line.
public protocol SpawnedProcess: Sendable {
    /// The child's process ID.
    var processIdentifier: Int32 { get }
    /// Lines from the child's stdout, without trailing `\n` or `\r\n`. Finishes at end of output.
    var stdoutLines: AsyncStream<String> { get }
    /// Sends `line` followed by a newline to the child's stdin, without waiting for the child to read it.
    /// Throws a `WaxwaneError` once the child has exited or stopped reading.
    func writeLine(_ line: String) throws
    func terminate()
    func waitForExit() async -> Int32
    func waitForShutdown() async
}

extension SpawnedProcess {
    public func waitForShutdown() async { _ = await waitForExit() }
}

public protocol ProcessSpawning: Sendable {
    func spawn(_ command: Command) throws -> any SpawnedProcess
}
