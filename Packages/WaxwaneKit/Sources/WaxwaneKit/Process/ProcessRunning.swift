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

    public init(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String],
        stdin: Data? = nil,
        timeout: Duration = .seconds(30)
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.stdin = stdin
        self.timeout = timeout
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
    /// Runs the command to completion. Throws `WaxwaneError.timeout` after terminating
    /// the child if it outlives `command.timeout`.
    func run(_ command: Command) async throws -> ProcessResult
}

/// A long-lived child process that is talked to line by line.
public protocol SpawnedProcess: Sendable {
    /// Lines from the child's stdout, without trailing newlines. Finishes at end of output.
    var stdoutLines: AsyncStream<String> { get }
    /// Writes `line` followed by a newline to the child's stdin.
    func writeLine(_ line: String) throws
    func terminate()
    func waitForExit() async -> Int32
}

public protocol ProcessSpawning: Sendable {
    func spawn(_ command: Command) throws -> any SpawnedProcess
}
