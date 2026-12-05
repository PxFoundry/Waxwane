import Foundation
import Synchronization
import Testing
@testable import WaxwaneKit

@Suite struct ProcessTests {
    private static let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]

    // MARK: ProcessRunner

    @Test func runnerCapturesOutput() async throws {
        let result = try await ProcessRunner().run(
            Command(executable: URL(filePath: "/bin/echo"), arguments: ["hi"], environment: Self.environment))
        #expect(result.stdoutText == "hi\n")
        #expect(result.exitCode == 0)
    }

    @Test func runnerPassesStdin() async throws {
        let result = try await ProcessRunner().run(
            Command(executable: URL(filePath: "/bin/cat"), environment: Self.environment, stdin: Data("y\n".utf8)))
        #expect(result.stdoutText == "y\n")
        #expect(result.exitCode == 0)
    }

    @Test func runnerCapturesStderrAndExitCode() async throws {
        let result = try await ProcessRunner().run(
            Command(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "echo out; echo err >&2; exit 3"], environment: Self.environment))
        #expect(result.stdoutText == "out\n")
        #expect(String(decoding: result.stderr, as: UTF8.self) == "err\n")
        #expect(result.exitCode == 3)
    }

    @Test func runnerHandlesLargeOutputWithoutDeadlock() async throws {
        let payload = Data(repeating: UInt8(ascii: "x"), count: 1_000_000)
        let result = try await ProcessRunner().run(
            Command(executable: URL(filePath: "/bin/cat"), environment: Self.environment, stdin: payload, timeout: .seconds(10)))
        #expect(result.stdout == payload)
        #expect(result.exitCode == 0)
    }

    @Test func runnerTimesOut() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: WaxwaneError.timeout) {
            try await ProcessRunner().run(
                Command(executable: URL(filePath: "/bin/sleep"), arguments: ["5"], environment: Self.environment, timeout: .milliseconds(200)))
        }
        #expect(clock.now - start < .seconds(2))
    }

    @Test func runnerTimesOutWhenGrandchildHoldsPipe() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: WaxwaneError.timeout) {
            try await ProcessRunner().run(
                Command(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "sleep 5 & echo hi"], environment: Self.environment,
                        timeout: .milliseconds(300)))
        }
        #expect(clock.now - start < .seconds(2))
    }

    @Test func runnerPassesEnvironment() async throws {
        let result = try await ProcessRunner().run(
            Command(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "echo $WAXWANE_TEST"],
                    environment: ["WAXWANE_TEST": "value"]))
        #expect(result.stdoutText == "value\n")
    }

    @Test func spawnStreamsLines() async throws {
        let process = try ProcessRunner().spawn(
            Command(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "echo a; echo b"], environment: Self.environment))
        var lines: [String] = []
        for await line in process.stdoutLines { lines.append(line) }
        #expect(lines == ["a", "b"])
        #expect(await process.waitForExit() == 0)
    }

    @Test func spawnAcceptsWrittenLines() async throws {
        let process = try ProcessRunner().spawn(
            Command(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "read x; echo got:$x"], environment: Self.environment))
        try process.writeLine("ping")
        var lines: [String] = []
        for await line in process.stdoutLines { lines.append(line) }
        #expect(lines == ["got:ping"])
        #expect(await process.waitForExit() == 0)
    }

    /// A long-lived child, such as `cswap auto` or `codex app-server`, writes a line and then waits;
    /// the line must arrive while it waits, not when it exits.
    @Test func spawnDeliversLinesBeforeTheChildExits() async throws {
        let process = try ProcessRunner().spawn(
            Command(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "echo first; read x; echo second:$x"], environment: Self.environment))
        defer { process.terminate() }
        let lines = Mutex<[String]>([])
        let reader = Task {
            for await line in process.stdoutLines { lines.withLock { $0.append(line) } }
        }
        defer { reader.cancel() }

        #expect(await waitUntil { lines.withLock { $0 } == ["first"] })
        try process.writeLine("ping")
        #expect(await waitUntil { lines.withLock { $0 } == ["first", "second:ping"] })
    }

    /// Polls `condition` for up to three seconds.
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test func spawnTerminateStopsChild() async throws {
        let process = try ProcessRunner().spawn(
            Command(executable: URL(filePath: "/bin/sleep"), arguments: ["5"], environment: Self.environment))
        let clock = ContinuousClock()
        let start = clock.now
        process.terminate()
        _ = await process.waitForExit()
        #expect(clock.now - start < .seconds(2))
    }

    // MARK: ExecutableLocator

    let home = URL(filePath: "/Users/test")

    func locator(
        overrides: [String: String] = [:],
        executables: Set<String>,
        runner: FakeRunner = FakeRunner { _ in ProcessResult(exitCode: 1, stdout: Data(), stderr: Data()) }
    ) -> ExecutableLocator {
        let box = Mutex(executables)
        return ExecutableLocator(
            home: home, overrides: { overrides },
            fileIsExecutable: { path in box.withLock { $0.contains(path) } },
            runner: runner)
    }

    @Test func locatorPrefersOverride() async {
        let locator = locator(
            overrides: ["cswap": "/custom/bin/cswap"],
            executables: ["/custom/bin/cswap", "/Users/test/.local/bin/cswap"])
        #expect(await locator.locate(.cswap) == URL(filePath: "/custom/bin/cswap"))
    }

    @Test func locatorSearchesDirsInOrder() async {
        let locator = locator(executables: ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"])
        #expect(await locator.locate(.codex) == URL(filePath: "/opt/homebrew/bin/codex"))
    }

    @Test func locatorPrefersLocalBin() async {
        let locator = locator(executables: ["/Users/test/.local/bin/uv", "/opt/homebrew/bin/uv"])
        #expect(await locator.locate(.uv) == URL(filePath: "/Users/test/.local/bin/uv"))
    }

    @Test func locatorFallsBackToLoginShell() async throws {
        let runner = FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data("/custom/cswap\n".utf8), stderr: Data()) }
        let locator = locator(executables: ["/custom/cswap"], runner: runner)
        #expect(await locator.locate(.cswap) == URL(filePath: "/custom/cswap"))
        let command = try #require(runner.commands.first)
        #expect(command.executable == URL(filePath: "/bin/zsh"))
        #expect(command.arguments == ["-lc", "command -v cswap"])
    }

    /// The login shell runs with the child environment, not Waxwane's own.
    @Test func locatorAsksTheLoginShellWithTheChildEnvironment() async throws {
        let runner = FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data("/custom/cswap\n".utf8), stderr: Data()) }
        let locator = locator(executables: ["/custom/cswap"], runner: runner)
        _ = await locator.locate(.cswap)
        let command = try #require(runner.commands.first)
        #expect(command.environment == locator.childEnvironment)
    }

    /// Profile scripts can print before the answer; the last line is the path.
    @Test func locatorTakesTheLastLineOfTheLoginShellsOutput() async {
        let output = "Welcome back!\nnvm: using node 22\n  /custom/cswap  \n\n"
        let runner = FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data(output.utf8), stderr: Data()) }
        let locator = locator(executables: ["/custom/cswap"], runner: runner)
        #expect(await locator.locate(.cswap) == URL(filePath: "/custom/cswap"))
    }

    /// A lookup that was already asking the login shell when `invalidate()` ran doesn't put its
    /// answer back in the cache.
    @Test(arguments: [true, false])
    func locatorDoesNotCacheALookupStartedBeforeInvalidate(found: Bool) async {
        let runner = GatedShellRunner(answer: found ? "/custom/cswap" : nil)
        let locator = ExecutableLocator(
            home: home, overrides: { [:] }, fileIsExecutable: { $0 == "/custom/cswap" }, runner: runner)

        let lookup = Task { await locator.locate(.cswap) }
        await runner.calls.wait(for: 1)
        await locator.invalidate()
        runner.release()
        #expect(await lookup.value == (found ? URL(filePath: "/custom/cswap") : nil))

        // The next lookup asks again rather than trusting the earlier answer or miss.
        let again = Task { await locator.locate(.cswap) }
        runner.release()
        _ = await again.value
        #expect(runner.calls.count == 2)
    }

    @Test func locatorIgnoresNonExecutableShellResult() async {
        let runner = FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data("cswap: aliased to foo\n".utf8), stderr: Data()) }
        let locator = locator(executables: [], runner: runner)
        #expect(await locator.locate(.cswap) == nil)
    }

    @Test func locatorReturnsNilWhenAbsent() async {
        let locator = locator(executables: [])
        #expect(await locator.locate(.codex) == nil)
    }

    @Test func locatorCachesSuccessfulLookups() async {
        let runner = FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data("/custom/cswap\n".utf8), stderr: Data()) }
        let locator = locator(executables: ["/custom/cswap"], runner: runner)
        _ = await locator.locate(.cswap)
        _ = await locator.locate(.cswap)
        #expect(runner.commands.count == 1)
        await locator.invalidate()
        _ = await locator.locate(.cswap)
        #expect(runner.commands.count == 2)
    }

    @Test func locatorDoesNotCacheMisses() async {
        let installed = Mutex<Set<String>>([])
        let locator = ExecutableLocator(
            home: home, overrides: { [:] },
            fileIsExecutable: { path in installed.withLock { $0.contains(path) } },
            runner: FakeRunner { _ in ProcessResult(exitCode: 1, stdout: Data(), stderr: Data()) })
        #expect(await locator.locate(.uv) == nil)
        installed.withLock { _ = $0.insert("/usr/local/bin/uv") }
        #expect(await locator.locate(.uv) == URL(filePath: "/usr/local/bin/uv"))
    }

    /// Spec §7.5: the login shell is asked once. A miss is remembered for ten minutes, or until
    /// `invalidate()`, while the fixed directories are still checked on every lookup.
    @Test func locatorAsksTheLoginShellOncePerMiss() async {
        let clock = ManualClock()
        let installed = Mutex<Set<String>>([])
        let runner = FakeRunner { _ in ProcessResult(exitCode: 1, stdout: Data(), stderr: Data()) }
        let locator = ExecutableLocator(
            home: home, overrides: { [:] },
            fileIsExecutable: { path in installed.withLock { $0.contains(path) } },
            runner: runner, now: { clock.now() })

        #expect(await locator.locate(.cswap) == nil)
        #expect(await locator.locate(.cswap) == nil)
        #expect(runner.commands.count == 1)

        clock.advance(by: 9 * 60)
        #expect(await locator.locate(.cswap) == nil)
        #expect(runner.commands.count == 1)
        clock.advance(by: 2 * 60)
        #expect(await locator.locate(.cswap) == nil)
        #expect(runner.commands.count == 2)

        await locator.invalidate()
        #expect(await locator.locate(.cswap) == nil)
        #expect(runner.commands.count == 3)

        // A tool installed into a searched directory is found despite the remembered miss.
        installed.withLock { _ = $0.insert("/Users/test/.local/bin/cswap") }
        #expect(await locator.locate(.cswap) == URL(filePath: "/Users/test/.local/bin/cswap"))
        #expect(runner.commands.count == 3)
    }

    @Test func locatorReResolvesWhenCachedExecutableDisappears() async {
        let installed = Mutex<Set<String>>(["/opt/homebrew/bin/codex", "/usr/local/bin/codex"])
        let locator = ExecutableLocator(
            home: home, overrides: { [:] },
            fileIsExecutable: { path in installed.withLock { $0.contains(path) } },
            runner: FakeRunner { _ in ProcessResult(exitCode: 1, stdout: Data(), stderr: Data()) })
        #expect(await locator.locate(.codex) == URL(filePath: "/opt/homebrew/bin/codex"))
        installed.withLock { _ = $0.remove("/opt/homebrew/bin/codex") }
        #expect(await locator.locate(.codex) == URL(filePath: "/usr/local/bin/codex"))
    }

    @Test func childPathOrder() {
        let locator = locator(executables: [])
        #expect(locator.childEnvironment["PATH"]
            == "/Users/test/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(locator.childEnvironment["HOME"] == "/Users/test")
    }

    @Test func childEnvironmentHandlesDirectoryHomeURL() {
        let locator = ExecutableLocator(
            home: URL(filePath: "/Users/test/", directoryHint: .isDirectory), overrides: { [:] },
            fileIsExecutable: { _ in false },
            runner: FakeRunner { _ in ProcessResult(exitCode: 1, stdout: Data(), stderr: Data()) })
        #expect(locator.childEnvironment["PATH"]?.hasPrefix("/Users/test/.local/bin:") == true)
        #expect(locator.childEnvironment["HOME"] == "/Users/test")
    }
}

/// Answers the login shell's `command -v` only once the test calls `release()`, once per call.
private final class GatedShellRunner: ProcessRunning {
    let calls = Occurrences()
    private let releases = Occurrences()
    private let answer: String?

    init(answer: String?) {
        self.answer = answer
    }

    func release() {
        releases.record()
    }

    func run(_ command: Command) async throws -> ProcessResult {
        calls.record()
        await releases.wait(for: calls.count)
        guard let answer else { return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data()) }
        return ProcessResult(exitCode: 0, stdout: Data((answer + "\n").utf8), stderr: Data())
    }
}
