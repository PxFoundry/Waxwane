import Darwin
import Foundation

/// Finds Codex app-server processes that keep a sign-in in memory and that a switch can't restart:
/// ones other apps run for themselves, such as T3 Code's. Codex's own daemon (restarted after a
/// switch) and Waxwane's own servers aren't counted.
public struct CodexServerScanner: Sendable {
    /// A running app-server and the app that started it, when one can be named.
    public struct Server: Equatable, Sendable {
        public var pid: pid_t
        public var owner: String?
    }

    private let inspector: any ProcessListing
    private let ownPID: pid_t

    public init(inspector: any ProcessListing = SystemProcessInspector(), ownPID: pid_t = getpid()) {
        self.inspector = inspector
        self.ownPID = ownPID
    }

    public func otherServers() -> [Server] {
        inspector.allProcesses().sorted().compactMap { pid in
            guard pid != ownPID, let command = inspector.commandLine(of: pid),
                  Self.isUnmanagedAppServer(executable: command.executable, arguments: command.arguments),
                  !ancestors(of: pid).contains(ownPID) else { return nil }
            return Server(pid: pid, owner: owner(of: pid))
        }
    }

    /// `codex app-server`, but not the daemon (`--managed-daemon`) or its `daemon` subcommands.
    static func isUnmanagedAppServer(executable: String, arguments: [String]) -> Bool {
        let name = URL(filePath: arguments.first ?? executable).lastPathComponent
        let executableName = URL(filePath: executable).lastPathComponent
        guard name == "codex" || executableName == "codex", arguments.dropFirst().first == "app-server" else {
            return false
        }
        return !arguments.contains("--managed-daemon") && arguments.dropFirst(2).first != "daemon"
    }

    /// The parents of `pid`, nearest first, up to launchd.
    private func ancestors(of pid: pid_t) -> [pid_t] {
        var chain: [pid_t] = []
        var current = pid
        while let parent = inspector.parent(of: current), parent > 1, !chain.contains(parent), chain.count < 64 {
            chain.append(parent)
            current = parent
        }
        return chain
    }

    /// The name of the nearest app bundle among `pid`'s parents, such as "T3 Code (Beta)".
    private func owner(of pid: pid_t) -> String? {
        for parent in ancestors(of: pid) {
            guard let executable = inspector.commandLine(of: parent)?.executable,
                  let range = executable.range(of: ".app/Contents/MacOS/") else { continue }
            return URL(filePath: String(executable[..<range.lowerBound])).lastPathComponent
        }
        return nil
    }
}
