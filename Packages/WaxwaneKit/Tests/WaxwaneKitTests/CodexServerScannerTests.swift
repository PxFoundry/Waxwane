import Darwin
import Foundation
import Testing
@testable import WaxwaneKit

/// A process table: each pid's parent and command line.
private struct FakeProcessList: ProcessListing {
    var processes: [pid_t: (parent: pid_t, executable: String, arguments: [String])]

    func allProcesses() -> [pid_t] { Array(processes.keys) }
    func isAlive(_ pid: pid_t) -> Bool { processes[pid] != nil }
    func startTime(of pid: pid_t) -> ProcessStartTime? { nil }
    func commandLine(of pid: pid_t) -> (executable: String, arguments: [String])? {
        processes[pid].map { ($0.executable, $0.arguments) }
    }
    func parent(of pid: pid_t) -> pid_t? { processes[pid]?.parent }
    func signal(_ pid: pid_t, _ signal: Int32) {}
}

@Suite struct CodexServerScannerTests {
    private static let daemonCodex =
        "/Users/me/.codex/packages/app-server-daemon/releases/0.174.0-aarch64-apple-darwin/bin/codex"
    private static let t3 = "/Applications/T3 Code (Beta).app/Contents/MacOS/T3 Code (Beta)"

    /// The processes seen on a real machine: Codex's daemon and its supervisor, T3 Code running its
    /// own server, a terminal `codex` session, and Waxwane with a server of its own.
    private var machine: FakeProcessList {
        FakeProcessList(processes: [
            100: (1, Self.daemonCodex, [Self.daemonCodex, "app-server", "daemon", "pid-update-loop"]),
            101: (1, Self.daemonCodex, [Self.daemonCodex, "app-server", "--listen", "unix://", "--managed-daemon"]),
            200: (1, Self.t3, [Self.t3, "--require", "x"]),
            201: (200, "/Users/me/.local/bin/codex", ["codex", "app-server", "-c", "thread_unload_delay_secs=0"]),
            300: (1, "/bin/zsh", ["-zsh"]),
            301: (300, "/Users/me/.local/bin/codex", ["codex"]),
            400: (1, "/Applications/Waxwane.app/Contents/MacOS/Waxwane", ["Waxwane"]),
            401: (400, "/Users/me/.local/bin/codex", ["/Users/me/.local/bin/codex", "app-server"]),
        ])
    }

    @Test func findsOtherAppsServersOnly() {
        let servers = CodexServerScanner(inspector: machine, ownPID: 400).otherServers()
        #expect(servers == [CodexServerScanner.Server(pid: 201, owner: "T3 Code (Beta)")])
    }

    @Test func nothingWhenOnlyTheDaemonRuns() {
        var processes = machine
        processes.processes[201] = nil
        #expect(CodexServerScanner(inspector: processes, ownPID: 400).otherServers().isEmpty)
    }

    @Test func aServerWithoutAnAppHasNoOwner() {
        var processes = machine
        processes.processes[302] = (300, "/Users/me/.local/bin/codex", ["codex", "app-server"])
        let servers = CodexServerScanner(inspector: processes, ownPID: 400).otherServers()
        #expect(servers.contains(CodexServerScanner.Server(pid: 302, owner: nil)))
    }

    @Test func refusalNamesTheApp() {
        #expect(CodexSwitcher.refusal(for: []) == nil)
        #expect(CodexSwitcher.refusal(for: [.init(pid: 201, owner: "T3 Code (Beta)"), .init(pid: 202, owner: "T3 Code (Beta)")])
            == .commandFailed(command: "Codex", message:
                "Codex is running in T3 Code (Beta) and would keep using the current account. Close its Codex threads, then switch."))
        #expect(CodexSwitcher.refusal(for: [.init(pid: 302, owner: nil)])
            == .commandFailed(command: "Codex", message:
                "Another Codex process is running (pid 302) and would keep using the current account. Close it, then switch."))
    }

    @Test func switcherRefusesBeforeTouchingAnything() async throws {
        let root = try TemporaryDirectories("waxwane-scanner").make()
        let main = root.appending(path: "main")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        let store = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: FakeCodexKeychain())
        let extra = try await store.createPendingHome()
        await store.rememberMainEmail("one@example.com")
        try await store.commit(extra, displayName: "Two", email: "two@example.com")
        let switcher = CodexSwitcher(
            store: store, gate: CodexAccessGate(),
            connector: { _ in Issue.record("Codex was started"); throw WaxwaneError.timeout },
            mainDirectory: main, otherCodexServers: { [.init(pid: 201, owner: "T3 Code (Beta)")] })
        await #expect(throws: WaxwaneError.self) { try await switcher.switchTo(id: extra.id) }
        #expect(await store.homes()[0].email == "one@example.com")
        #expect(!(await store.hasPendingSwitch()))
    }

    @Test func systemListIncludesThisProcess() {
        #expect(SystemProcessInspector().allProcesses().contains(getpid()))
    }
}
