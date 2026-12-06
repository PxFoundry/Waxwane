import Darwin
import Foundation
import Synchronization
import Testing
@testable import WaxwaneKit

/// A process table for the reaper to inspect; signals are recorded, and only "kill" the fake entries.
private final class FakeProcessTable: ProcessInspecting {
    struct Entry {
        var executable: String
        var arguments: [String]
        var parent: pid_t
        /// Signals the process exits on; others are ignored, like a child that traps SIGTERM.
        var exitsOn: Set<Int32> = [SIGTERM, SIGKILL]
    }

    private let state: Mutex<(entries: [pid_t: Entry], signals: [String])>

    init(_ entries: [pid_t: Entry]) {
        state = Mutex((entries, []))
    }

    var signals: [String] { state.withLock { $0.signals } }

    func isAlive(_ pid: pid_t) -> Bool {
        state.withLock { $0.entries[pid] != nil }
    }

    func commandLine(of pid: pid_t) -> (executable: String, arguments: [String])? {
        state.withLock { $0.entries[pid].map { ($0.executable, $0.arguments) } }
    }

    func parent(of pid: pid_t) -> pid_t? {
        state.withLock { $0.entries[pid]?.parent }
    }

    func signal(_ pid: pid_t, _ signal: Int32) {
        state.withLock { state in
            state.signals.append("\(signal == SIGTERM ? "TERM" : signal == SIGKILL ? "KILL" : "\(signal)") \(pid)")
            if state.entries[pid]?.exitsOn.contains(signal) == true { state.entries[pid] = nil }
        }
    }
}

@Suite struct OrphanedEngineReaperTests {
    private static let python = "/Users/test/.local/share/uv/tools/claude-swap/bin/python3"
    private static let cswapAuto = [python, "/Users/test/.local/bin/cswap", "auto", "--json"]
    private static let waxwane = FakeProcessTable.Entry(
        executable: "/Applications/Waxwane.app/Contents/MacOS/Waxwane",
        arguments: ["/Applications/Waxwane.app/Contents/MacOS/Waxwane"], parent: 1)

    private func pidFile(_ contents: String?) throws -> AutoSwitchPIDFile {
        let url = FileManager.default.temporaryDirectory.appending(path: "waxwane-reaper-\(UUID().uuidString).pid")
        if let contents { try Data(contents.utf8).write(to: url) }
        return AutoSwitchPIDFile(url: url)
    }

    private func reaper(_ file: AutoSwitchPIDFile, _ table: FakeProcessTable) -> OrphanedEngineReaper {
        OrphanedEngineReaper(pidFile: file, inspector: table, sleep: { _ in await Task.yield() })
    }

    private func exists(_ file: AutoSwitchPIDFile) -> Bool {
        FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false))
    }

    @Test func stopsAnOrphanedCswapAuto() async throws {
        let file = try pidFile("500\n")
        let table = FakeProcessTable([500: .init(executable: Self.python, arguments: Self.cswapAuto, parent: 1)])
        #expect(await reaper(file, table).reap())
        #expect(table.signals == ["TERM 500"])
        #expect(!table.isAlive(500))
        #expect(!exists(file))
    }

    /// An orphan's parent might be anything but a running Waxwane, such as a shell or a dead Waxwane's
    /// reused pid.
    @Test func stopsCswapAutoWhoseParentIsNotWaxwane() async throws {
        let file = try pidFile("500")
        let table = FakeProcessTable([
            500: .init(executable: Self.python, arguments: Self.cswapAuto, parent: 400),
            400: .init(executable: "/bin/zsh", arguments: ["-zsh"], parent: 1),
        ])
        #expect(await reaper(file, table).reap())
        #expect(table.signals == ["TERM 500"])
    }

    @Test func killsAnOrphanThatIgnoresSIGTERM() async throws {
        let file = try pidFile("500")
        let table = FakeProcessTable([
            500: .init(executable: "/usr/local/bin/cswap", arguments: ["cswap", "auto", "--json"], parent: 1, exitsOn: [SIGKILL]),
        ])
        #expect(await reaper(file, table).reap())
        #expect(table.signals == ["TERM 500", "KILL 500"])
        #expect(!exists(file))
    }

    /// Another running Waxwane owns this engine, so it and its record are left alone.
    @Test func leavesTheChildOfARunningWaxwane() async throws {
        let file = try pidFile("500")
        let table = FakeProcessTable([
            500: .init(executable: Self.python, arguments: Self.cswapAuto, parent: 300),
            300: Self.waxwane,
        ])
        #expect(!(await reaper(file, table).reap()))
        #expect(table.signals.isEmpty)
        #expect(exists(file))
    }

    /// The pid has been reused by something else; it must not be signalled.
    @Test(arguments: [
        ["/usr/bin/vim", "notes.txt"],
        [python, "/Users/test/.local/bin/cswap", "list", "--json"],
        [python, "/Users/test/bin/not-cswap", "auto"],
        ["/bin/sh", "-c", "cswap auto"],
    ])
    func leavesAProcessThatIsNotCswapAuto(_ arguments: [String]) async throws {
        let file = try pidFile("500")
        let table = FakeProcessTable([500: .init(executable: arguments[0], arguments: arguments, parent: 1)])
        #expect(!(await reaper(file, table).reap()))
        #expect(table.signals.isEmpty)
        #expect(!exists(file))
    }

    @Test func forgetsAPidThatIsNoLongerRunning() async throws {
        let file = try pidFile("500")
        let table = FakeProcessTable([:])
        #expect(!(await reaper(file, table).reap()))
        #expect(table.signals.isEmpty)
        #expect(!exists(file))
    }

    @Test(arguments: [nil, "", "garbage", "1", "0", "-5"])
    func ignoresAMissingOrUnusablePidFile(_ contents: String?) async throws {
        let file = try pidFile(contents)
        let table = FakeProcessTable([
            1: .init(executable: "/sbin/launchd", arguments: ["/sbin/launchd"], parent: 0),
        ])
        #expect(!(await reaper(file, table).reap()))
        #expect(table.signals.isEmpty)
        #expect(!exists(file))
    }

    // MARK: SystemProcessInspector

    /// An empty argument is kept: only the padding after the executable path is skipped.
    @Test func systemInspectorKeepsEmptyArguments() async throws {
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sh")
        child.arguments = ["-c", "sleep 30; :", "", "x"]
        try child.run()
        // `Process` signals the child's whole group, so the shell's sleep stops too.
        defer { if child.isRunning { child.terminate() } }

        let commandLine = try #require(SystemProcessInspector().commandLine(of: child.processIdentifier))
        #expect(commandLine.executable == "/bin/sh")
        #expect(commandLine.arguments == ["/bin/sh", "-c", "sleep 30; :", "", "x"])
    }

    /// Reads a process this test started itself; nothing else is inspected or signalled.
    @Test func systemInspectorReadsAChildItStarted() async throws {
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let pid = child.processIdentifier
        let inspector = SystemProcessInspector()

        #expect(inspector.isAlive(pid))
        let commandLine = try #require(inspector.commandLine(of: pid))
        #expect(commandLine.executable == "/bin/sleep")
        #expect(commandLine.arguments == ["/bin/sleep", "30"])
        #expect(inspector.parent(of: pid) == getpid())

        inspector.signal(pid, SIGTERM)
        child.waitUntilExit()
        #expect(!inspector.isAlive(pid))
        #expect(inspector.commandLine(of: pid) == nil)
    }
}
