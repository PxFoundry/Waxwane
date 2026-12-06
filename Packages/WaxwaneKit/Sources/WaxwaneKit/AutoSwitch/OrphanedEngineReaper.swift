import Darwin
import Foundation

/// At launch, stops a `cswap auto` that an earlier Waxwane left running, for example after a crash or
/// `kill -9`, so Waxwane's own engine never runs beside it (spec §4).
///
/// It acts only on the process the pidfile names, and only if that process is alive, started when the
/// record says, is running `cswap auto`, and isn't the child of a running Waxwane. Pids are reused, so
/// the pid alone is never enough; a record without a start time is discarded unused.
public struct OrphanedEngineReaper: Sendable {
    /// How long the orphan has to exit after SIGTERM before it gets SIGKILL.
    static let terminationGrace: Duration = .seconds(2)
    private static let pollInterval: Duration = .milliseconds(100)

    private let pidFile: AutoSwitchPIDFile
    private let inspector: any ProcessInspecting
    private let waxwaneExecutableName: String
    private let sleep: @Sendable (Duration) async -> Void

    public init(
        pidFile: AutoSwitchPIDFile,
        inspector: any ProcessInspecting = SystemProcessInspector(),
        waxwaneExecutableName: String = "Waxwane",
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.pidFile = pidFile
        self.inspector = inspector
        self.waxwaneExecutableName = waxwaneExecutableName
        self.sleep = sleep
    }

    /// Stops the orphan, if there is one, and waits for it to exit. Returns whether it signalled one.
    @discardableResult
    public func reap() async -> Bool {
        guard let record = pidFile.read() else {
            pidFile.remove()
            return false
        }
        let pid = record.pid
        guard let startTime = record.startTime else {
            pidFile.clear(pid)
            return false
        }
        let isOrphanedEngine = { self.isOrphanedEngine(pid, startedAt: startTime) }
        guard isOrphanedEngine() else {
            // A running Waxwane's child keeps its record; anything else is stale.
            if !isChildOfRunningWaxwane(pid) { pidFile.clear(pid) }
            return false
        }
        inspector.signal(pid, SIGTERM)
        if !(await waitForExit(pid, within: Self.terminationGrace)), isOrphanedEngine() {
            inspector.signal(pid, SIGKILL)
            _ = await waitForExit(pid, within: Self.terminationGrace)
        }
        pidFile.clear(pid)
        return true
    }

    private func isOrphanedEngine(_ pid: pid_t, startedAt startTime: ProcessStartTime) -> Bool {
        guard inspector.isAlive(pid), inspector.startTime(of: pid) == startTime,
            let commandLine = inspector.commandLine(of: pid)
        else { return false }
        return Self.isCswapAuto(commandLine.arguments) && !isChildOfRunningWaxwane(pid)
    }

    private func isChildOfRunningWaxwane(_ pid: pid_t) -> Bool {
        guard let parent = inspector.parent(of: pid), parent > 1, inspector.isAlive(parent),
            let executable = inspector.commandLine(of: parent)?.executable
        else { return false }
        return URL(filePath: executable).lastPathComponent == waxwaneExecutableName
    }

    /// `cswap auto`, run directly or, as a Python entry point, through its interpreter.
    static func isCswapAuto(_ arguments: [String]) -> Bool {
        zip(arguments, arguments.dropFirst()).contains { program, subcommand in
            URL(filePath: program).lastPathComponent == "cswap" && subcommand == "auto"
        }
    }

    private func waitForExit(_ pid: pid_t, within limit: Duration) async -> Bool {
        var waited = Duration.zero
        while inspector.isAlive(pid) {
            guard waited < limit else { return false }
            await sleep(Self.pollInterval)
            waited += Self.pollInterval
        }
        return true
    }
}
