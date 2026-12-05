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
        let output = PipeReader(stdout.fileHandleForReading)
        let errors = PipeReader(stderr.fileHandleForReading)
        let input: PipeWriter? = if let stdin, let data = command.stdin {
            PipeWriter(stdin.fileHandleForWriting, data: data)
        } else {
            nil
        }

        // The deadline covers the reads as well as the exit: a grandchild that inherited
        // the pipes can keep them open after the child itself has exited.
        let abort: @Sendable () -> Void = {
            child.stop()
            output.stop()
            errors.stop()
            input?.stop()
        }
        let watchdog = Task {
            try await Task.sleep(for: command.timeout)
            abort()
        }
        let result = await withTaskCancellationHandler {
            let exitCode = await child.waitForExit()
            return ProcessResult(exitCode: exitCode, stdout: await output.data(), stderr: await errors.data())
        } onCancel: {
            abort()
        }
        watchdog.cancel()
        if (try? await watchdog.value) != nil { throw WaxwaneError.timeout }
        try Task.checkCancellation()
        return result
    }

    public func spawn(_ command: Command) throws -> any SpawnedProcess {
        try LineProcess(command)
    }
}

/// Reads a pipe to its end without tying up a thread; `stop()` ends the read early.
private final class PipeReader: Sendable {
    private let channel: DispatchIO
    private let result = Promise<Data>()

    init(_ handle: FileHandle) {
        // The channel owns its own descriptor, so closing it can't race the FileHandle's.
        let fd = dup(handle.fileDescriptor)
        try? handle.close()
        let channel = DispatchIO(type: .stream, fileDescriptor: fd, queue: .global()) { _ in close(fd) }
        self.channel = channel
        let result = result
        let buffer = Mutex(Data())
        channel.read(offset: 0, length: Int.max, queue: .global()) { done, chunk, _ in
            if let chunk, !chunk.isEmpty {
                buffer.withLock { $0.append(contentsOf: chunk) }
            }
            if done {
                result.resolve(buffer.withLock { $0 })
                channel.close()
            }
        }
    }

    /// Everything read before end of file or `stop()`.
    func data() async -> Data {
        await result.value()
    }

    func stop() {
        channel.close(flags: .stop)
    }
}

/// Writes `data` to a pipe and closes it, without tying up a thread; `stop()` abandons the write.
private final class PipeWriter: Sendable {
    private let channel: DispatchIO

    init(_ handle: FileHandle, data: Data) {
        let fd = dup(handle.fileDescriptor)
        try? handle.close()
        // A child that exits without reading stdin must fail our write, not SIGPIPE us.
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        let channel = DispatchIO(type: .stream, fileDescriptor: fd, queue: .global()) { _ in close(fd) }
        self.channel = channel
        let bytes = data.withUnsafeBytes { DispatchData(bytes: $0) }
        channel.write(offset: 0, data: bytes, queue: .global()) { done, _, _ in
            if done { channel.close() }
        }
    }

    func stop() {
        channel.close(flags: .stop)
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

    /// Reads with `read(2)`, which returns whatever has arrived. `FileHandle.read(upToCount:)` waits for
    /// the full count or end of file, which would hold back a waiting child's lines until it exits.
    private static func splitLines(from handle: FileHandle, into continuation: AsyncStream<String>.Continuation) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(handle.fileDescriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            buffer.append(contentsOf: chunk[..<count])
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
    private let exit = Promise<Int32>()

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
        await exit.value()
    }
}

/// A value that arrives once and can be awaited any number of times, before or after it arrives.
private final class Promise<Value: Sendable>: Sendable {
    private struct State {
        var value: Value?
        var waiters: [CheckedContinuation<Value, Never>] = []
    }

    private let state = Mutex(State())

    /// Delivers `value` to every waiter. Only the first call has any effect.
    func resolve(_ value: Value) {
        let waiters = state.withLock { state -> [CheckedContinuation<Value, Never>] in
            guard state.value == nil else { return [] }
            state.value = value
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(returning: value) }
    }

    func value() async -> Value {
        await withCheckedContinuation { continuation in
            let value = state.withLock { state in
                if state.value == nil { state.waiters.append(continuation) }
                return state.value
            }
            if let value { continuation.resume(returning: value) }
        }
    }
}
