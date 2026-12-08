import Foundation
import Synchronization
import Testing
@testable import WaxwaneKit

/// How `ProcessRunner` starts, stops and talks to real child processes. Every process signalled here
/// is one these tests started, directly or through a shell they started.
@Suite(.timeLimit(.minutes(1))) struct ProcessLifecycleTests {
    private static let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]

    private func sh(_ script: String, stdin: Data? = nil, timeout: Duration = .seconds(30)) -> Command {
        Command(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", script], environment: Self.environment,
            stdin: stdin, timeout: timeout)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "waxwane-process-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Whether `process` exits within `limit`.
    private func exits(_ process: any SpawnedProcess, within limit: Duration) async -> Bool {
        let exited = Mutex(false)
        let waiter = Task {
            _ = await process.waitForExit()
            exited.withLock { $0 = true }
        }
        defer { waiter.cancel() }
        return await waitUntil(limit) { exited.withLock { $0 } }
    }

    /// The pid a test script wrote to `url`, if it has written it.
    private func pidIfWritten(to url: URL) -> pid_t? {
        (try? String(contentsOf: url, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The pid a test script wrote to `url`, once it has been written.
    private func pid(writtenTo url: URL) async -> pid_t? {
        _ = await waitUntil { pidIfWritten(to: url) != nil }
        return pidIfWritten(to: url)
    }

    private func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Kills a process a test started, if a failed test left it running.
    private func cleanUp(_ pid: pid_t?) {
        if let pid, isAlive(pid) { kill(pid, SIGKILL) }
    }

    /// Polls `condition` for up to `limit`.
    private func waitUntil(_ limit: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func path(_ url: URL) -> String {
        url.path(percentEncoded: false)
    }

    // MARK: run()

    /// The watchdog can fire just as the child exits, too late for its cancellation to stop it. The
    /// child's real exit wins.
    @Test func runReportsAnExitThatBeatsTheWatchdog() async throws {
        let runner = ProcessRunner(sleep: { _ in
            // Ignores cancellation, so the watchdog always fires, well after the child has exited.
            try? await Task.sleep(for: .seconds(2))
        })
        let result = try await runner.run(sh("echo done"))
        #expect(result.stdoutText == "done\n")
        #expect(result.exitCode == 0)
    }

    @Test func runChildLeadsItsOwnProcessGroup() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let acknowledged = directory.appending(path: "acknowledged")
        let group = Mutex<(pid_t, pid_t)?>(nil)
        let result = try await ProcessRunner().run(
            sh("echo $$; while [ ! -f '\(path(acknowledged))' ]; do sleep 0.02; done", timeout: .seconds(3))
        ) { line in
            if let pid = pid_t(line) {
                group.withLock { $0 = (pid, getpgid(pid)) }
                FileManager.default.createFile(atPath: acknowledged.path, contents: Data())
            }
        }
        #expect(result.exitCode == 0)
        let observed = try #require(group.withLock { $0 })
        #expect(observed.0 == observed.1)
    }

    @Test func spawnedGroupShutdownWaitsForGrandchild() async throws {
        var command = sh("(trap '' TERM; exec sleep 30) & echo $!; wait")
        command.stopsProcessGroup = true
        let process = try ProcessRunner().spawn(command)
        var lines = process.stdoutLines.makeAsyncIterator()
        let line = try #require(await lines.next())
        let grandchild = try #require(pid_t(line))
        defer { cleanUp(grandchild) }
        process.terminate()
        await process.waitForShutdown()
        #expect(!isAlive(grandchild))
    }

    /// The child exits at once, leaving a grandchild holding its output open; the timeout stops the grandchild.
    @Test func runTimeoutStopsGrandchildrenHoldingTheOutput() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let grandchildFile = directory.appending(path: "grandchild")
        await #expect(throws: WaxwaneError.timeout) {
            try await ProcessRunner().run(
                sh("sleep 30 & echo $! > '\(path(grandchildFile))'", timeout: .milliseconds(500)))
        }
        let grandchild = await pid(writtenTo: grandchildFile)
        defer { cleanUp(grandchild) }
        let pid = try #require(grandchild)
        #expect(await waitUntil { !isAlive(pid) })
    }

    /// A grandchild that ignores SIGTERM is killed once the grace period is over.
    @Test func runTimeoutKillsGrandchildrenThatIgnoreSIGTERM() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let grandchildFile = directory.appending(path: "grandchild")
        await #expect(throws: WaxwaneError.timeout) {
            try await ProcessRunner().run(
                sh("(trap '' TERM; exec sleep 30) & echo $! > '\(path(grandchildFile))'; wait",
                   timeout: .milliseconds(500)))
        }
        let grandchild = await pid(writtenTo: grandchildFile)
        defer { cleanUp(grandchild) }
        let pid = try #require(grandchild)
        #expect(await waitUntil(.seconds(5)) { !isAlive(pid) })
    }

    /// Once the timed-out group has gone, the SIGKILL scheduled for after the grace period is dropped,
    /// so it can't reach a group that later reuses the id.
    /// The grace is long enough for SIGTERM to empty the group on a busy machine, and the wait outlasts it.
    @Test func runDropsTheDelayedKillOnceTheGroupHasGone() async throws {
        let signals = Mutex<[Int32]>([])
        let runner = ProcessRunner(killGrace: .milliseconds(1500)) { group, signal in
            signals.withLock { $0.append(signal) }
            killpg(group, signal)
        }
        await #expect(throws: WaxwaneError.timeout) {
            try await runner.run(sh("exec sleep 30", timeout: .milliseconds(300)))
        }
        try await Task.sleep(for: .milliseconds(2500))
        #expect(signals.withLock { $0 } == [SIGTERM])
    }

    @Test func runStillKillsAGroupThatOutlivesSIGTERM() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let grandchildFile = directory.appending(path: "grandchild")
        let signals = Mutex<[Int32]>([])
        let runner = ProcessRunner(killGrace: .milliseconds(200)) { group, signal in
            signals.withLock { $0.append(signal) }
            killpg(group, signal)
        }
        await #expect(throws: WaxwaneError.timeout) {
            try await runner.run(
                sh("(trap '' TERM; exec sleep 30) & echo $! > '\(path(grandchildFile))'", timeout: .milliseconds(300)))
        }
        let grandchild = await pid(writtenTo: grandchildFile)
        defer { cleanUp(grandchild) }
        let pid = try #require(grandchild)
        #expect(await waitUntil { !isAlive(pid) })
        #expect(signals.withLock { $0 } == [SIGTERM, SIGKILL])
    }

    @Test func cancellingRunStopsGrandchildren() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let grandchildFile = directory.appending(path: "grandchild")
        let run = Task { try await ProcessRunner().run(sh("sleep 30 & echo $! > '\(path(grandchildFile))'")) }
        let grandchild = await pid(writtenTo: grandchildFile)
        defer { cleanUp(grandchild) }

        let start = ContinuousClock.now
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(ContinuousClock.now - start < .seconds(2))
        let pid = try #require(grandchild)
        #expect(await waitUntil { !isAlive(pid) })
    }

    @Test func cancellingRunStopsTheChild() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let childFile = directory.appending(path: "child")
        let run = Task { try await ProcessRunner().run(sh("echo $$ > '\(path(childFile))'; exec sleep 30")) }
        let child = await pid(writtenTo: childFile)
        defer { cleanUp(child) }

        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        let pid = try #require(child)
        #expect(await waitUntil { !isAlive(pid) })
    }

    /// Once the child has exited, run() is over: stdin isn't fed to a grandchild that kept it open.
    @Test func runStopsWritingStdinWhenItReturns() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let received = directory.appending(path: "received")
        let done = directory.appending(path: "done")
        let payload = Data(repeating: UInt8(ascii: "x"), count: 1_000_000)
        // The grandchild starts reading stdin only after the child has exited.
        let script = "exec 3<&0; ( sleep 0.3; cat > '\(path(received))'; touch '\(path(done))' ) <&3 >/dev/null 2>&1 & exit 0"

        let result = try await ProcessRunner().run(sh(script, stdin: payload))
        #expect(result.exitCode == 0)

        #expect(await waitUntil(.seconds(5)) { FileManager.default.fileExists(atPath: path(done)) })
        let size = try FileManager.default.attributesOfItem(atPath: path(received))[.size] as? Int
        #expect((size ?? .max) < payload.count)
    }

    /// Lines reach the caller while the command runs: this child waits for the test to see its first line.
    @Test func runStreamsOutputLinesAsTheyArrive() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let seen = directory.appending(path: "seen")
        let lines = Mutex<[String]>([])
        let script = "echo one; echo warning >&2; while [ ! -e '\(path(seen))' ]; do sleep 0.05; done; printf 'two\\r\\nthree'"

        let result = try await ProcessRunner().run(sh(script, timeout: .seconds(10))) { line in
            lines.withLock { $0.append(line) }
            if line == "one" { FileManager.default.createFile(atPath: path(seen), contents: nil) }
        }

        #expect(Set(lines.withLock { $0 }) == ["one", "warning", "two", "three"])
        #expect(lines.withLock { $0.filter { $0 != "warning" } } == ["one", "two", "three"])
        #expect(result.stdoutText == "one\ntwo\r\nthree")
        #expect(String(decoding: result.stderr, as: UTF8.self) == "warning\n")
    }

    // MARK: spawn()

    @Test func spawnStripsCarriageReturns() async throws {
        let process = try ProcessRunner().spawn(sh("printf 'a\\r\\nb\\r\\nc'"))
        var lines: [String] = []
        for await line in process.stdoutLines { lines.append(line) }
        #expect(lines == ["a", "b", "c"])
    }

    @Test func spawnWritesInitialStdinBeforeLaterLines() async throws {
        let process = try ProcessRunner().spawn(
            Command(
                executable: URL(filePath: "/bin/sh"), arguments: ["-c", "read a; read b; echo $a$b"],
                environment: Self.environment, stdin: Data("1\n".utf8)))
        try process.writeLine("2")
        var lines: [String] = []
        for await line in process.stdoutLines { lines.append(line) }
        #expect(lines == ["12"])
        #expect(await process.waitForExit() == 0)
    }

    /// A child that closes stdin unread fails the initial write; spawn neither blocks nor throws on it,
    /// and the child is still the caller's to stop.
    @Test func spawnDoesNotBlockOnStdinTheChildRefuses() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let childFile = directory.appending(path: "child")
        let payload = Data(repeating: UInt8(ascii: "x"), count: 1_000_000)
        defer { cleanUp(pidIfWritten(to: childFile)) }

        let start = ContinuousClock.now
        let process = try ProcessRunner().spawn(
            sh("echo $$ > '\(path(childFile))'; exec 0<&-; echo ready; exec sleep 30", stdin: payload))
        #expect(ContinuousClock.now - start < .seconds(1))

        var lines = process.stdoutLines.makeAsyncIterator()
        #expect(await lines.next() == "ready")
        process.terminate()
        _ = await process.waitForExit()
        #expect(!isAlive(process.processIdentifier))
    }

    /// A spawned child that has exited can leave a grandchild holding its output; terminating still
    /// stops the grandchild.
    @Test func terminateStopsTheGroupOfASpawnedChildThatHasExited() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let grandchildFile = directory.appending(path: "grandchild")
        let process = try ProcessRunner().spawn(sh("sleep 30 & echo $! > '\(path(grandchildFile))'"))
        _ = await process.waitForExit()
        let grandchild = await pid(writtenTo: grandchildFile)
        defer { cleanUp(grandchild) }
        let pid = try #require(grandchild)

        process.terminate()
        #expect(await waitUntil { !isAlive(pid) })
    }

    /// A spawned child that has exited with nothing left in its group isn't signalled: the group id
    /// may already belong to someone else.
    @Test func terminateLeavesAnEmptyGroupAlone() async throws {
        let signals = Mutex<[Int32]>([])
        let runner = ProcessRunner(killGrace: .milliseconds(200)) { group, signal in
            signals.withLock { $0.append(signal) }
            killpg(group, signal)
        }
        let process = try runner.spawn(
            Command(executable: URL(filePath: "/usr/bin/true"), environment: Self.environment))
        _ = await process.waitForExit()
        process.terminate()
        try await Task.sleep(for: .milliseconds(600))
        #expect(signals.withLock { $0 }.isEmpty)
    }

    /// Once SIGTERM has emptied a spawned child's group, the delayed SIGKILL is dropped. The grace is
    /// long enough for SIGTERM to empty the group on a busy machine, and the wait outlasts it.
    @Test func terminateDropsTheDelayedKillOnceASpawnedGroupHasGone() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let grandchildFile = directory.appending(path: "grandchild")
        let signals = Mutex<[Int32]>([])
        let runner = ProcessRunner(killGrace: .milliseconds(1500)) { group, signal in
            signals.withLock { $0.append(signal) }
            killpg(group, signal)
        }
        let process = try runner.spawn(sh("sleep 30 & echo $! > '\(path(grandchildFile))'"))
        _ = await process.waitForExit()
        let grandchild = await pid(writtenTo: grandchildFile)
        defer { cleanUp(grandchild) }
        let pid = try #require(grandchild)

        process.terminate()
        #expect(await waitUntil { !isAlive(pid) })
        try await Task.sleep(for: .milliseconds(2500))
        #expect(signals.withLock { $0 } == [SIGTERM])
    }

    /// A child that somehow leads no process group of its own is still stopped on a timeout.
    @Test func runTimeoutStopsAChildWithoutItsOwnGroup() async throws {
        let directory = try temporaryDirectory()
        defer { remove(directory) }
        let childFile = directory.appending(path: "child")
        let runner = ProcessRunner(groupLed: { _ in nil })
        let start = ContinuousClock.now
        await #expect(throws: WaxwaneError.timeout) {
            try await runner.run(sh("echo $$ > '\(path(childFile))'; exec sleep 30", timeout: .milliseconds(300)))
        }
        #expect(ContinuousClock.now - start < .seconds(5))
        let child = pidIfWritten(to: childFile)
        defer { cleanUp(child) }
        let pid = try #require(child)
        #expect(await waitUntil { !isAlive(pid) })
    }

    /// Output nobody reads any more is closed, so a child that keeps writing finds out and exits.
    @Test func abandoningSpawnedOutputClosesThePipe() async throws {
        let process = try ProcessRunner().spawn(sh("while echo y; do sleep 0.01; done"))
        defer { process.terminate() }
        let reader = Task { for await _ in process.stdoutLines {} }
        try await Task.sleep(for: .milliseconds(100))
        reader.cancel()
        #expect(await exits(process, within: .seconds(3)))
    }

    @Test func writeLineAfterExitThrows() async throws {
        let process = try ProcessRunner().spawn(
            Command(executable: URL(filePath: "/usr/bin/true"), environment: Self.environment))
        #expect(await process.waitForExit() == 0)
        #expect(throws: WaxwaneError.self) { try process.writeLine("late") }
    }

    /// Callers terminate their children, but one that's dropped by mistake doesn't outlive its process.
    @Test func droppingASpawnedProcessTerminatesItsChild() async throws {
        var process: (any SpawnedProcess)? = try ProcessRunner().spawn(sh("echo ready; exec sleep 30"))
        let pid = try #require(process?.processIdentifier)
        defer { cleanUp(pid) }
        var lines = try #require(process?.stdoutLines).makeAsyncIterator()
        #expect(await lines.next() == "ready")

        process = nil
        #expect(await waitUntil { !isAlive(pid) })
    }

    /// Long-lived children don't each tie up a thread waiting on their output, so many at once all deliver.
    @Test func manySpawnedChildrenDeliverTheirOutput() async throws {
        let count = 80
        let processes = try (0..<count).map { _ in try ProcessRunner().spawn(sh("echo ready; exec sleep 30")) }
        defer { processes.forEach { $0.terminate() } }

        let ready = Mutex(0)
        let readers = processes.map { process in
            Task {
                var lines = process.stdoutLines.makeAsyncIterator()
                if await lines.next() == "ready" { ready.withLock { $0 += 1 } }
            }
        }
        defer { readers.forEach { $0.cancel() } }
        #expect(await waitUntil(.seconds(10)) { ready.withLock { $0 } == count })
    }
}
