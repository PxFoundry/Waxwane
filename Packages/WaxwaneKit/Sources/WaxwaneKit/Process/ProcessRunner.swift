import Foundation
import Synchronization

/// Runs and spawns child processes with Foundation's `Process`.
public struct ProcessRunner: ProcessRunning, ProcessSpawning {
    public init() {}

    public func run(_ command: Command) async throws -> ProcessResult {
        let stdout = Pipe()
        let stderr = Pipe()
        let stdin = command.stdin.map { _ in Pipe() }
        let child = Child(command, stdin: stdin ?? FileHandle.nullDevice, stdout: stdout, stderr: stderr)
        try child.launch()

        // Read both streams and write stdin concurrently, so a child that fills one
        // pipe while we're busy with another can't deadlock.
        let output = Self.readToEnd(stdout.fileHandleForReading)
        let errors = Self.readToEnd(stderr.fileHandleForReading)
        if let stdin, let data = command.stdin {
            Self.write(data, to: stdin.fileHandleForWriting)
        }

        let watchdog = Task {
            try await Task.sleep(for: command.timeout)
            child.stop()
        }
        let exitCode = await withTaskCancellationHandler {
            await child.waitForExit()
        } onCancel: {
            child.stop()
        }
        watchdog.cancel()
        // Don't wait for the readers on these paths: a grandchild may still hold the pipes open.
        if (try? await watchdog.value) != nil { throw WaxwaneError.timeout }
        try Task.checkCancellation()

        return ProcessResult(exitCode: exitCode, stdout: await output.value, stderr: await errors.value)
    }

    public func spawn(_ command: Command) throws -> any SpawnedProcess {
        try LineProcess(command)
    }

    private static func readToEnd(_ handle: FileHandle) -> Task<Data, Never> {
        Task {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(returning: (try? handle.readToEnd()) ?? Data())
                }
            }
        }
    }

    private static func write(_ data: Data, to handle: FileHandle) {
        DispatchQueue.global().async {
            try? handle.write(contentsOf: data)
            try? handle.close()
        }
    }
}

/// A spawned child whose stdout is delivered line by line.
private final class LineProcess: SpawnedProcess {
    let stdoutLines: AsyncStream<String>
    private let child: Child
    private let stdin: FileHandle
    private let writeLock = Mutex(())

    init(_ command: Command) throws {
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        // stderr is discarded so a chatty child can't block on a full, unread pipe.
        child = Child(command, stdin: stdinPipe, stdout: stdoutPipe, stderr: FileHandle.nullDevice)
        stdin = stdinPipe.fileHandleForWriting
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        stdoutLines = stream
        try child.launch()

        let reader = stdoutPipe.fileHandleForReading
        DispatchQueue.global().async {
            Self.splitLines(from: reader, into: continuation)
        }
        if let data = command.stdin {
            try writeLock.withLock { _ in try stdin.write(contentsOf: data) }
        }
    }

    func writeLine(_ line: String) throws {
        try writeLock.withLock { _ in try stdin.write(contentsOf: Data((line + "\n").utf8)) }
    }

    func terminate() {
        child.stop()
    }

    func waitForExit() async -> Int32 {
        await child.waitForExit()
    }

    private static func splitLines(from handle: FileHandle, into continuation: AsyncStream<String>.Continuation) {
        var buffer = Data()
        while let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                continuation.yield(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
        }
        if !buffer.isEmpty {
            continuation.yield(String(decoding: buffer, as: UTF8.self))
        }
        continuation.finish()
    }
}

/// Owns one `Process` and its exit status.
///
/// `Process` isn't `Sendable`; after launch this only calls its thread-safe
/// members (`terminate`, `isRunning`, `processIdentifier`).
private final class Child: @unchecked Sendable {
    private let process = Process()
    private let command: Command
    private let exit = ExitStatus()

    /// `stdin`, `stdout` and `stderr` are each a `Pipe` or a `FileHandle`.
    init(_ command: Command, stdin: Any, stdout: Any, stderr: Any) {
        self.command = command
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        if let pipe = stdin as? Pipe {
            // A child that exits without reading stdin must fail our write, not SIGPIPE us.
            _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        }
        let exit = exit
        process.terminationHandler = { exit.resolve($0.terminationStatus) }
    }

    func launch() throws {
        do {
            try process.run()
        } catch {
            throw WaxwaneError.commandFailed(
                command: command.executable.path(percentEncoded: false),
                message: error.localizedDescription)
        }
    }

    /// Sends SIGTERM, then SIGKILL if the child is still running after a grace period.
    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    func waitForExit() async -> Int32 {
        await exit.wait()
    }
}

/// An exit status that can be awaited any number of times, before or after it arrives.
private final class ExitStatus: Sendable {
    private struct State {
        var status: Int32?
        var waiters: [CheckedContinuation<Int32, Never>] = []
    }

    private let state = Mutex(State())

    func resolve(_ status: Int32) {
        let waiters = state.withLock { state in
            state.status = status
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(returning: status) }
    }

    func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            let status = state.withLock { state in
                if state.status == nil { state.waiters.append(continuation) }
                return state.status
            }
            if let status { continuation.resume(returning: status) }
        }
    }
}
