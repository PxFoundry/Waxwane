import Foundation

/// Codex's background app-server daemon. It keeps the sign-in it started with in memory and serves
/// sessions opened from editors and the CLI, so after a switch it must restart to use the new account.
public struct CodexDaemon: Sendable {
    private let runner: any ProcessRunning
    private let locator: any ExecutableLocating

    public init(runner: any ProcessRunning, locator: any ExecutableLocating) {
        self.runner = runner
        self.locator = locator
    }

    /// Restarts the daemon if it's running, and returns whether it was. Never starts one: a Codex
    /// without the daemon, or with none running, is left alone.
    public func restartIfRunning() async throws -> Bool {
        guard let codex = await locator.locate(.codex) else { return false }
        let environment = locator.childEnvironment
        let version = try await runner.run(Command(
            executable: codex, arguments: ["app-server", "daemon", "version"], environment: environment,
            timeout: .seconds(15)))
        guard version.exitCode == 0, Self.isRunning(version.stdout) else { return false }
        let restart = try await runner.run(Command(
            executable: codex, arguments: ["app-server", "daemon", "restart"], environment: environment,
            timeout: .seconds(60)))
        guard restart.exitCode == 0 else {
            let detail = String(decoding: restart.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw WaxwaneError.commandFailed(command: "codex app-server daemon restart",
                                             message: detail.isEmpty ? "exit \(restart.exitCode)" : detail)
        }
        return true
    }

    /// Whether `codex app-server daemon version` reported a running daemon.
    static func isRunning(_ output: Data) -> Bool {
        let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any]
        return json?["status"] as? String == "running"
    }
}
