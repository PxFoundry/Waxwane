import Foundation
import Synchronization
import Testing
@testable import WaxwaneKit

private func ok(_ out: String, err: String = "", code: Int32 = 0) -> ProcessResult {
    ProcessResult(exitCode: code, stdout: Data(out.utf8), stderr: Data(err.utf8))
}

private func manager(
    locator: FakeLocator = FakeLocator(), http: FakeHTTP = FakeHTTP("{}"),
    _ handler: @escaping @Sendable (Command) -> ProcessResult
) -> (ClaudeSwapManager, FakeRunner) {
    let runner = FakeRunner(handler)
    return (ClaudeSwapManager(runner: runner, locator: locator, http: http), runner)
}

@Suite struct VersionComparatorTests {
    @Test(arguments: [
        ("1.3.0", "1.2.0", true),
        ("1.2.0", "1.2.0", false),
        ("1.10.0", "1.9.9", true),
        ("2.0.0rc1", "1.9.0", true),
        ("1.3.0rc1", "1.3.0", false),
        ("1.2", "1.2.0", false),
        ("1.3.0", "1.3.0rc1", true),
        ("1.3.0b2", "1.3.0a3", true),
        ("1.3.0rc1", "1.3.0b9", true),
        ("1.3.0.dev1", "1.3.0a1", false),
        ("1.3.0a1", "1.3.0.dev1", true),
        ("1.3.0rc2", "1.3.0rc1", true),
        ("1.2.0.post1", "1.2.0", true),
        ("1.2.0", "1.2.0.post1", false),
        ("1.2.0.post2", "1.2.0.post1", true),
        ("1.2.0-post1", "1.2.0", true),
        ("1.2.1", "1.2.0.post9", true),
        ("1.2.0.post1", "1.2.0rc1", true),
    ])
    func versionCompare(candidate: String, current: String, expected: Bool) {
        #expect(VersionComparator.isNewer(candidate, than: current) == expected)
    }
}

@Suite struct LegacyMenuBarStatusTests {
    @Test func parsesLegacyStatus() {
        let running = "Menu bar service: running (pid 880)\n  starts at login: yes\n  plist: /x\n  build: 1.2.0\n  auto-switch: on"
        #expect(LegacyMenuBarStatus.parse(running) == .installed(running: true, autoSwitchOn: true))
        #expect(LegacyMenuBarStatus.parse("Menu bar service is not installed.\nStart it with: cswap menubar") == .notInstalled)
        #expect(LegacyMenuBarStatus.parse("Menu bar service: stopped\n  auto-switch: off")
            == .installed(running: false, autoSwitchOn: false))
    }
}

@Suite struct ClaudeSwapManagerTests {
    @Test func detectInstalled() async {
        let (m, runner) = manager { _ in ok("cswap 1.2.0\n") }
        #expect(await m.detect() == .installed(version: "1.2.0"))
        #expect(runner.commands.first?.arguments == ["--version"])
        #expect(runner.commands.first?.environment == ["PATH": "/fake/bin", "HOME": "/fake"])
    }

    @Test func detectMissingWithUv() async {
        let (m, _) = manager(locator: FakeLocator(missing: [.cswap])) { _ in ok("") }
        #expect(await m.detect() == .missing(uvAvailable: true))
    }

    @Test func detectMissingWithoutUv() async {
        let (m, _) = manager(locator: FakeLocator(found: false)) { _ in ok("") }
        #expect(await m.detect() == .missing(uvAvailable: false))
    }

    @Test func detectBroken() async {
        let (m, _) = manager { _ in ok("", err: " boom \n", code: 1) }
        #expect(await m.detect() == .broken(message: "boom"))
        let (m2, _) = manager { _ in ok("", code: 3) }
        #expect(await m2.detect() == .broken(message: "cswap exited with status 3"))
        let (m3, _) = manager { _ in ok("") }
        #expect(await m3.detect() == .broken(message: "cswap exited with status 0"))
    }

    @Test func installArguments() async throws {
        let (m, runner) = manager { _ in ok("installed\n") }
        let output = try await m.install()
        #expect(output == "installed\n")
        let command = try #require(runner.commands.first)
        #expect(command.executable.path == "/fake/uv")
        #expect(command.arguments == ["tool", "install", "claude-swap"])
        #expect(command.timeout == .seconds(300))
    }

    /// uv reports progress on stderr; every line reaches the caller, and the result is still stdout.
    @Test func installStreamsOutputLines() async throws {
        let (m, _) = manager { _ in ok("installed\n", err: "Resolved 3 packages\nInstalled 1 executable: cswap\n") }
        let lines = Mutex<[String]>([])
        let output = try await m.install { line in lines.withLock { $0.append(line) } }
        #expect(output == "installed\n")
        #expect(Set(lines.withLock { $0 }) == ["installed", "Resolved 3 packages", "Installed 1 executable: cswap"])
    }

    @Test func installWithoutUvThrows() async {
        let (m, _) = manager(locator: FakeLocator(missing: [.uv])) { _ in ok("") }
        await #expect(throws: WaxwaneError.executableNotFound("uv")) { try await m.install() }
    }

    @Test func installFailureCarriesStderr() async {
        let (m, _) = manager { _ in ok("", err: "no network\n", code: 2) }
        await #expect(throws: WaxwaneError.commandFailed(command: "uv tool install claude-swap", message: "no network")) {
            try await m.install()
        }
    }

    @Test func latestFromPyPI() async throws {
        let http = FakeHTTP(#"{"info":{"version":"1.3.0"}}"#)
        let (m, _) = manager(http: http) { _ in ok("") }
        #expect(try await m.latestVersion() == "1.3.0")
        #expect(http.urls == [URL(string: "https://pypi.org/pypi/claude-swap/json")!])
    }

    @Test func latestFromBadJSONThrowsDecoding() async {
        let (m, _) = manager(http: FakeHTTP("nope")) { _ in ok("") }
        do {
            _ = try await m.latestVersion()
            Issue.record("expected a throw")
        } catch let error as WaxwaneError {
            if case .decoding = error { return }
            Issue.record("expected .decoding, got \(error)")
        } catch {
            Issue.record("expected WaxwaneError, got \(error)")
        }
    }

    @Test func upgradeUnchanged() async throws {
        let (m, runner) = manager { c in
            c.arguments == ["upgrade"] ? ok("already up to date\n") : ok("cswap 1.2.0\n")
        }
        #expect(try await m.upgrade() == .unchanged(version: "1.2.0", output: "already up to date\n"))
        let upgrade = try #require(runner.commands.first { $0.arguments == ["upgrade"] })
        #expect(upgrade.timeout == .seconds(300))
    }

    @Test func upgradeUpgraded() async throws {
        let versionCalls = Mutex(0)
        let (m, _) = manager { c in
            if c.arguments == ["upgrade"] { return ok("upgraded\n") }
            let n = versionCalls.withLock { $0 += 1; return $0 }
            return ok(n == 1 ? "cswap 1.2.0\n" : "cswap 1.3.0\n")
        }
        #expect(try await m.upgrade() == .upgraded(from: "1.2.0", to: "1.3.0"))
    }

    /// `cswap upgrade` can move the executable, so the locator forgets where it was before the version
    /// is read again.
    @Test func upgradeForgetsLocationsBeforeRereadingTheVersion() async throws {
        let events = Mutex<[String]>([])
        let locator = RecordingLocator { events.withLock { $0.append("invalidate") } }
        let runner = FakeRunner { c in
            events.withLock { $0.append(c.arguments.joined(separator: " ")) }
            return c.arguments == ["upgrade"] ? ok("upgraded\n") : ok("cswap 1.2.0\n")
        }
        let m = ClaudeSwapManager(runner: runner, locator: locator, http: FakeHTTP("{}"))
        _ = try await m.upgrade()
        #expect(events.withLock { $0 } == ["--version", "upgrade", "invalidate", "--version"])
    }

    @Test func upgradeFailureThrows() async {
        let (m, _) = manager { c in
            c.arguments == ["upgrade"] ? ok("", err: "denied\n", code: 1) : ok("cswap 1.2.0\n")
        }
        await #expect(throws: WaxwaneError.commandFailed(command: "cswap upgrade", message: "denied")) {
            try await m.upgrade()
        }
    }

    @Test func upgradeThrowsWhenNotInstalled() async {
        let (m, _) = manager(locator: FakeLocator(missing: [.cswap])) { _ in ok("") }
        await #expect(throws: WaxwaneError.executableNotFound("cswap")) { try await m.upgrade() }
    }

    @Test func legacyStatusReadsServiceStatus() async {
        let (m, runner) = manager { _ in ok("Menu bar service: running (pid 1)\n  auto-switch: off") }
        #expect(await m.legacyMenuBarStatus() == .installed(running: true, autoSwitchOn: false))
        #expect(runner.commands.first?.arguments == ["menubar", "--service-status"])
    }

    @Test func legacyStatusMissingCswapIsNotInstalled() async {
        let (m, _) = manager(locator: FakeLocator(found: false)) { _ in ok("") }
        #expect(await m.legacyMenuBarStatus() == .notInstalled)
    }

    @Test(arguments: [WaxwaneError.timeout, .commandFailed(command: "cswap", message: "spawn failed")])
    func legacyStatusRunnerFailureIsUnknown(_ error: WaxwaneError) async {
        let runner = FakeRunner(failure: { _ in error }) { _ in ok("") }
        let m = ClaudeSwapManager(runner: runner, locator: FakeLocator(), http: FakeHTTP("{}"))
        #expect(await m.legacyMenuBarStatus() == .unknown)
    }

    /// `cswap menubar --service-status` takes about 15 seconds on a real Mac.
    @Test func legacyStatusAllowsASlowCommand() async {
        let (m, runner) = manager { _ in ok("Menu bar service is not installed.\n") }
        _ = await m.legacyMenuBarStatus()
        #expect(runner.commands.first?.timeout == .seconds(60))
    }

    @Test func legacyStatusParsesStdoutOnFailure() async {
        let (m, _) = manager { _ in ok("Menu bar service is not installed.\n", code: 1) }
        #expect(await m.legacyMenuBarStatus() == .notInstalled)
    }

    /// Empty output from a failing command says nothing, so auto-switch stays blocked.
    @Test func legacyStatusEmptyOutputIsUnknown() async {
        let (m, _) = manager { _ in ok("", code: 1) }
        #expect(await m.legacyMenuBarStatus() == .unknown)
        #expect(LegacyMenuBarStatus.parse("") == .unknown)
        #expect(LegacyMenuBarStatus.parse("\n  \n") == .unknown)
    }

    @Test func uninstallLegacy() async throws {
        let (m, runner) = manager { _ in ok("") }
        try await m.uninstallLegacyMenuBar()
        #expect(runner.commands.first?.arguments == ["menubar", "--uninstall-service"])
        // Uninstalling the service can take as long as checking its status, or longer.
        #expect(runner.commands.first?.timeout == .seconds(120))
        let (failing, _) = manager { _ in ok("", err: "x", code: 1) }
        await #expect(throws: WaxwaneError.self) { try await failing.uninstallLegacyMenuBar() }
    }

    @Test func updateCheckDaily() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(UpdateCheckPolicy.isDue(lastCheck: nil, now: now))
        #expect(!UpdateCheckPolicy.isDue(lastCheck: now.addingTimeInterval(-86_399), now: now))
        #expect(UpdateCheckPolicy.isDue(lastCheck: now.addingTimeInterval(-86_400), now: now))
    }
}

/// Finds every tool, like `FakeLocator`, and reports each `invalidate()`.
private struct RecordingLocator: ExecutableLocating {
    let onInvalidate: @Sendable () -> Void
    let childEnvironment = ["PATH": "/fake/bin", "HOME": "/fake"]

    func locate(_ tool: Tool) async -> URL? { URL(filePath: "/fake/\(tool.rawValue)") }
    func invalidate() async { onInvalidate() }
}
