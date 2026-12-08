import Foundation
import Synchronization
import Testing
@testable import WaxwaneKit

@Suite struct CodexDaemonTests {
    private let temporary = TemporaryDirectories("waxwane-daemon")

    private func result(_ stdout: String, exit: Int32 = 0, stderr: String = "") -> ProcessResult {
        ProcessResult(exitCode: exit, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8))
    }

    private func runner(status: String, versionExit: Int32 = 0, restartExit: Int32 = 0) -> FakeRunner {
        FakeRunner { command in
            switch command.arguments.last {
            case "version": result(#"{"status":"\#(status)","backend":"pid"}"#, exit: versionExit)
            case "restart": result("", exit: restartExit, stderr: restartExit == 0 ? "" : "socket busy")
            default: result("", exit: 1)
            }
        }
    }

    @Test func restartsARunningDaemon() async throws {
        let runner = runner(status: "running")
        #expect(try await CodexDaemon(runner: runner, locator: FakeLocator()).restartIfRunning())
        #expect(runner.commands.map(\.arguments) == [
            ["app-server", "daemon", "version"], ["app-server", "daemon", "restart"],
        ])
    }

    @Test func neverStartsADaemonThatIsntRunning() async throws {
        for runner in [runner(status: "stopped"), runner(status: "running", versionExit: 2)] {
            #expect(try await !CodexDaemon(runner: runner, locator: FakeLocator()).restartIfRunning())
            #expect(runner.commands.map { $0.arguments.last } == ["version"])
        }
        let missing = runner(status: "running")
        #expect(try await !CodexDaemon(runner: missing, locator: FakeLocator(found: false)).restartIfRunning())
        #expect(missing.commands.isEmpty)
    }

    @Test func reportsAFailedRestart() async {
        let daemon = CodexDaemon(runner: runner(status: "running", restartExit: 1), locator: FakeLocator())
        await #expect(throws: WaxwaneError.commandFailed(command: "codex app-server daemon restart", message: "socket busy")) {
            try await daemon.restartIfRunning()
        }
    }

    // MARK: Switcher

    private func auth(_ id: String, _ email: String) throws -> Data {
        let claims = try JSONEncoder().encode(["email": email]).base64EncodedString()
        return try JSONEncoder().encode(["tokens": ["account_id": id, "refresh_token": id, "id_token": "x.\(claims).x"]])
    }

    /// A store with one@ active and two@ as an extra, and a switcher whose reads see the swap.
    private func switcher(restartDaemon: @escaping @Sendable () async throws -> Void) async throws
        -> (CodexSwitcher, CodexHomeStore, String) {
        let root = try temporary.make()
        let main = root.appending(path: "main")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        let store = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: FakeCodexKeychain())
        let extra = try await store.createPendingHome()
        let directory = try #require(await store.directory(for: extra))
        try auth("one", "one@example.com").write(to: main.appending(path: "auth.json"))
        try auth("two", "two@example.com").write(to: directory.appending(path: "auth.json"))
        await store.rememberMainEmail("one@example.com")
        try await store.commit(extra, displayName: "Two", email: "two@example.com")
        let one = FakeCodexRPC(account: #"{"account":{"email":"one@example.com"}}"#)
        let two = FakeCodexRPC(account: #"{"account":{"email":"two@example.com"}}"#)
        let reads = Mutex<[Bool: Int]>([:])
        let switcher = CodexSwitcher(store: store, gate: CodexAccessGate(), connector: { home in
            let isMain = home == nil
            let count = reads.withLock { counts in
                counts[isMain, default: 0] += 1
                return counts[isMain, default: 0]
            }
            return (isMain == (count == 1)) ? one : two
        }, mainDirectory: main, restartDaemon: restartDaemon)
        return (switcher, store, extra.id)
    }

    @Test func switchRestartsTheDaemonAfterVerifying() async throws {
        let restarts = Mutex(0)
        let (switcher, store, id) = try await switcher { restarts.withLock { $0 += 1 } }
        try await switcher.switchTo(id: id)
        #expect(restarts.withLock { $0 } == 1)
        #expect(await store.homes()[0].email == "two@example.com")
    }

    @Test func failedDaemonRestartKeepsTheSwitch() async throws {
        let (switcher, store, id) = try await switcher { throw WaxwaneError.timeout }
        await #expect(throws: CodexSwitcher.DaemonRestartFailed.self) { try await switcher.switchTo(id: id) }
        #expect(await store.homes()[0].email == "two@example.com")
        #expect(!(await store.hasPendingSwitch()))
    }
}
