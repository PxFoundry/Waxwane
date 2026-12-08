import Foundation
import Synchronization

/// Runs and spawns child processes with Foundation's `Process`.
///
/// `Process` starts each child as the leader of a new process group. `run()` relies on that: a timeout
/// or cancellation signals the whole group, so grandchildren stop too. A spawned process can opt in
/// to group termination; otherwise `terminate()` stops its child or the group after the child exits.
public struct ProcessRunner: ProcessRunning, ProcessSpawning {
    /// After the deadline, how long output may keep arriving from a child that has already exited.
    /// Output held open longer than this belongs to a grandchild, and the run times out.
    static let outputDrainGrace: Duration = .milliseconds(250)

    /// Waits out a run's timeout; tests replace it to fire the watchdog at a chosen moment.
    private let sleep: @Sendable (Duration) async throws -> Void
    private let signals: ChildSignals

    public init() {
        self.init(sleep: { try await Task.sleep(for: $0) })
    }

    init(
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        killGrace: Duration = .seconds(2),
        signalGroup: @escaping @Sendable (pid_t, Int32) -> Void = { killpg($0, $1) },
        groupLed: @escaping @Sendable (pid_t) -> pid_t? = ChildSignals.groupLed(by:)
    ) {
        self.sleep = sleep
        signals = ChildSignals(killGrace: killGrace, signalGroup: signalGroup, groupLed: groupLed)
    }

    public func run(_ command: Command) async throws -> ProcessResult {
        try await run(command, lines: nil)
    }

    public func run(
        _ command: Command, onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult {
        try await run(command, lines: onOutputLine)
    }

    public func spawn(_ command: Command) throws -> any SpawnedProcess {
        try LineProcess(command, signals: signals)
    }

    private func run(_ command: Command, lines: (@Sendable (String) -> Void)?) async throws -> ProcessResult {
        let stdout = Pipe()
        let stderr = Pipe()
        let stdin = command.stdin.map { _ in Pipe() }
        let child = Child(
            command, stdin: stdin ?? FileHandle.nullDevice, stdout: stdout, stderr: stderr, stopsProcessGroup: true,
            signals: signals)
        try child.launch()

        // Read both streams and write stdin concurrently, so a child that fills one pipe while we're
        // busy with another can't deadlock. Both readers report lines on one queue, so they never overlap.
        let lineQueue = DispatchQueue(label: "app.pxfoundry.waxwane.process-output")
        let output = PipeReader(stdout.fileHandleForReading, queue: lineQueue, onLine: lines)
        let errors = PipeReader(stderr.fileHandleForReading, queue: lineQueue, onLine: lines)
        let input = stdin.map { PipeWriter($0.fileHandleForWriting) }
        if let input, let data = command.stdin {
            input.write(data)
            input.finish()
        }
        // stdin belongs to this run: nothing more is written once it returns, even to a grandchild.
        defer { input?.stop() }

        // The deadline covers the reads as well as the exit: a grandchild that inherited the pipes can
        // keep them open after the child itself has exited.
        let abort: @Sendable () -> Void = {
            child.stop()
            output.stop()
            errors.stop()
            input?.stop()
        }
        let outcome = RunOutcome()
        let sleep = sleep
        let watchdog = Task {
            guard (try? await sleep(command.timeout)) != nil else { return }
            // A child that has exited by the deadline keeps its real exit, so long as its output ends.
            if child.hasExited, (try? await Task.sleep(for: Self.outputDrainGrace)) == nil { return }
            if outcome.timeOut() { abort() }
        }
        let result = await withTaskCancellationHandler {
            let exitCode = await child.waitForExit()
            return ProcessResult(exitCode: exitCode, stdout: await output.data(), stderr: await errors.data())
        } onCancel: {
            abort()
        }
        watchdog.cancel()
        // Nothing in the group outlived the run, so a SIGKILL still pending from `stop()` is dropped.
        child.forgetGroupIfEmpty()
        guard outcome.complete() else { throw WaxwaneError.timeout }
        try Task.checkCancellation()
        return result
    }
}

/// Whether a run finished or timed out, whichever happened first.
private final class RunOutcome: Sendable {
    private enum State { case running, completed, timedOut }

    private let state = Mutex(State.running)

    /// Records that the run finished; returns false if it had already timed out.
    func complete() -> Bool {
        state.withLock { state in
            if state == .running { state = .completed }
            return state == .completed
        }
    }

    /// Records that the deadline passed; returns false if the run had already finished.
    func timeOut() -> Bool {
        state.withLock { state in
            if state == .running { state = .timedOut }
            return state == .timedOut
        }
    }
}

/// Reads a pipe to its end without tying up a thread; `stop()` ends the read early.
private final class PipeReader: Sendable {
    private let channel: DispatchIO
    private let result = Promise<Data>()

    /// - Parameter onLine: Called on `queue` with each line as it arrives.
    init(_ handle: FileHandle, queue: DispatchQueue, onLine: (@Sendable (String) -> Void)?) {
        let channel = Self.channel(reading: handle)
        self.channel = channel
        let result = result
        let state = Mutex((data: Data(), lines: LineSplitter()))
        channel.read(offset: 0, length: Int.max, queue: queue) { done, chunk, _ in
            if let chunk, !chunk.isEmpty {
                let lines = state.withLock { state -> [String] in
                    state.data.append(contentsOf: chunk)
                    return onLine == nil ? [] : state.lines.append(chunk)
                }
                lines.forEach { onLine?($0) }
            }
            if done {
                let (data, last) = state.withLock { state in (state.data, state.lines.finish()) }
                if let last { onLine?(last) }
                result.resolve(data)
                channel.close()
            }
        }
    }

    /// A channel that delivers whatever has arrived, rather than waiting to fill a buffer, on a
    /// descriptor of its own, so closing it can't race the `FileHandle`'s.
    static func channel(reading handle: FileHandle) -> DispatchIO {
        let fd = dup(handle.fileDescriptor)
        try? handle.close()
        let channel = DispatchIO(type: .stream, fileDescriptor: fd, queue: .global()) { _ in close(fd) }
        channel.setLimit(lowWater: 1)
        return channel
    }

    /// Everything read before end of file or `stop()`.
    func data() async -> Data {
        await result.value()
    }

    func stop() {
        channel.close(flags: .stop)
    }
}

/// Writes to a pipe in order without blocking the caller.
private final class PipeWriter: Sendable {
    private let channel: DispatchIO
    private let failed = Mutex(false)

    init(_ handle: FileHandle) {
        let fd = dup(handle.fileDescriptor)
        try? handle.close()
        // A child that exits without reading stdin must fail our write, not SIGPIPE us.
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        channel = DispatchIO(type: .stream, fileDescriptor: fd, queue: .global()) { _ in close(fd) }
    }

    /// True once a write has failed, for example because the reader closed the pipe.
    var hasFailed: Bool { failed.withLock { $0 } }

    func write(_ data: Data) {
        let bytes = data.withUnsafeBytes { DispatchData(bytes: $0) }
        channel.write(offset: 0, data: bytes, queue: .global()) { [self] done, _, error in
            if done, error != 0 { failed.withLock { $0 = true } }
        }
    }

    /// Closes the pipe once everything written so far has gone, so the reader sees end of file.
    func finish() {
        channel.close()
    }

    /// Abandons anything not yet written and closes the pipe.
    func stop() {
        channel.close(flags: .stop)
    }
}

/// A spawned child whose stdout is delivered line by line.
private final class LineProcess: SpawnedProcess {
    let stdoutLines: AsyncStream<String>
    private let child: Child
    private let input: PipeWriter

    init(_ command: Command, signals: ChildSignals) throws {
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        // stderr is discarded so a chatty child can't block on a full, unread pipe.
        let child = Child(
            command, stdin: stdinPipe, stdout: stdoutPipe, stderr: FileHandle.nullDevice, stopsProcessGroup: command.stopsProcessGroup,
            signals: signals)
        try child.launch()
        // Nothing from here on throws, so a launched child always has an owner to stop it.
        self.child = child
        stdoutLines = Self.lines(from: stdoutPipe.fileHandleForReading)
        input = PipeWriter(stdinPipe.fileHandleForWriting)
        if let data = command.stdin { input.write(data) }
    }

    /// A safety net: callers terminate their children, but one dropped by mistake doesn't outlive Waxwane.
    deinit {
        input.stop()
        let child = child
        child.stop()
        // Keeps the child's `Process` until it has exited and been reaped.
        Task { _ = await child.waitForExit() }
    }

    var processIdentifier: Int32 { child.processIdentifier }

    /// Queues `line` for the child's stdin; throws if the child has exited or an earlier write failed.
    func writeLine(_ line: String) throws {
        guard !child.hasExited, !input.hasFailed else {
            throw WaxwaneError.commandFailed(command: child.name, message: "The process is no longer reading input.")
        }
        input.write(Data((line + "\n").utf8))
    }

    func terminate() {
        child.stop()
    }

    func waitForExit() async -> Int32 {
        await child.waitForExit()
    }

    func waitForShutdown() async {
        await child.waitForShutdown()
    }

    /// Reads as data arrives, without holding a thread, and yields each complete line. Once nobody is
    /// reading, the pipe is closed, so a child that keeps writing learns of it.
    private static func lines(from handle: FileHandle) -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        let channel = PipeReader.channel(reading: handle)
        continuation.onTermination = { _ in channel.close(flags: .stop) }
        let splitter = Mutex(LineSplitter())
        let queue = DispatchQueue(label: "app.pxfoundry.waxwane.spawned-output")
        channel.read(offset: 0, length: Int.max, queue: queue) { done, chunk, _ in
            if let chunk, !chunk.isEmpty {
                splitter.withLock { $0.append(chunk) }.forEach { continuation.yield($0) }
            }
            if done {
                if let last = splitter.withLock({ $0.finish() }) { continuation.yield(last) }
                continuation.finish()
                channel.close()
            }
        }
        return stream
    }
}

/// How a child is signalled when stopped: the grace period before SIGKILL, and how a process group
/// is signalled, which tests replace to record the signals.
struct ChildSignals: Sendable {
    var killGrace: Duration
    var signalGroup: @Sendable (pid_t, Int32) -> Void
    /// The process group a just-launched child leads, if any; tests replace it to have none.
    var groupLed: @Sendable (pid_t) -> pid_t?

    /// `Process` makes the child a group leader. A child that has already exited and been reaped can't
    /// be asked, but its group, if any members remain, still has its pid as its id. Waxwane's own group
    /// is never taken for the child's.
    static func groupLed(by pid: pid_t) -> pid_t? {
        let observed = getpgid(pid)
        guard observed == pid || (observed == -1 && errno == ESRCH), pid != getpgrp() else { return nil }
        return pid
    }
}

/// Owns one `Process` and its exit status.
///
/// `Process` isn't `Sendable`; after launch this only calls its thread-safe
/// members (`terminate`, `isRunning`, `processIdentifier`).
private final class Child: @unchecked Sendable {
    private let process = Process()
    private let command: Command
    private let stopsProcessGroup: Bool
    private let signals: ChildSignals
    private let exit = Promise<Int32>()
    /// The process group the child leads, once launched; nil if it leads none, or once the group has gone.
    private let group = Mutex<pid_t?>(nil)

    /// `stdin`, `stdout` and `stderr` are each a `Pipe` or a `FileHandle`.
    ///
    /// - Parameter stopsProcessGroup: Whether `stop()` always signals the child's whole process group,
    ///   grandchildren included. Otherwise it signals the child, or its group once the child has exited.
    init(_ command: Command, stdin: Any, stdout: Any, stderr: Any, stopsProcessGroup: Bool, signals: ChildSignals) {
        self.command = command
        self.stopsProcessGroup = stopsProcessGroup
        self.signals = signals
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        let exit = exit
        process.terminationHandler = { exit.resolve($0.terminationStatus) }
    }

    var name: String { command.executable.path(percentEncoded: false) }

    var processIdentifier: Int32 { process.processIdentifier }

    var hasExited: Bool { exit.isResolved }

    func launch() throws {
        do {
            try process.run()
        } catch {
            throw WaxwaneError.commandFailed(command: name, message: error.localizedDescription)
        }
        let led = signals.groupLed(process.processIdentifier)
        group.withLock { $0 = led }
    }

    /// Sends SIGTERM, then SIGKILL to anything still running after a grace period.
    func stop() {
        // A child that leads no group of its own, or whose grandchildren needn't go with it while it
        // runs, is signalled directly.
        if process.isRunning, !stopsProcessGroup || group.withLock({ $0 }) == nil {
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds(signals.killGrace)) { [self] in
                if process.isRunning { kill(pid, SIGKILL) }
            }
            return
        }
        // The group outlives its leader while grandchildren remain, so it's signalled even if the
        // child itself has exited, but never once it's empty, as its id may since have been reused.
        forgetGroupIfEmpty()
        guard let group = group.withLock({ $0 }) else { return }
        signals.signalGroup(group, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds(signals.killGrace)) { [self] in
            forgetGroupIfEmpty()
            if self.group.withLock({ $0 }) == group { signals.signalGroup(group, SIGKILL) }
        }
    }

    /// Forgets the process group once the child has exited and no member of its group is left.
    func forgetGroupIfEmpty() {
        guard hasExited else { return }
        group.withLock { group in
            if let id = group, killpg(id, 0) == -1, errno == ESRCH { group = nil }
        }
    }

    /// Waits for the child to exit and, for a stopped process group, for the group to empty. A group
    /// member that outlives SIGKILL (stuck in uninterruptible I/O, say) is given up on after the kill
    /// grace plus a few seconds, so a caller never waits forever.
    func waitForShutdown() async {
        _ = await waitForExit()
        guard stopsProcessGroup else { return }
        let deadline = ContinuousClock.now + signals.killGrace + .seconds(5)
        while true {
            forgetGroupIfEmpty()
            if group.withLock({ $0 }) == nil { return }
            if ContinuousClock.now >= deadline {
                group.withLock { $0 = nil }
                return
            }
            // Shutdown must finish even if the caller's task has been cancelled.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { continuation.resume() }
            }
        }
    }

    func waitForExit() async -> Int32 {
        await exit.value()
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

/// A value that arrives once and can be awaited any number of times, before or after it arrives.
private final class Promise<Value: Sendable>: Sendable {
    private struct State {
        var value: Value?
        var waiters: [CheckedContinuation<Value, Never>] = []
    }

    private let state = Mutex(State())

    var isResolved: Bool { state.withLock { $0.value != nil } }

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
