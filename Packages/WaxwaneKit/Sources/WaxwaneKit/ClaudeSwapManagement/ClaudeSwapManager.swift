import Foundation

public enum ClaudeSwapInstallState: Equatable, Sendable {
    case installed(version: String)
    case missing(uvAvailable: Bool)
    case broken(message: String)
}

public enum UpgradeOutcome: Equatable, Sendable {
    case upgraded(from: String, to: String)
    case unchanged(version: String, output: String)
}

public protocol HTTPFetching: Sendable {
    func data(from url: URL) async throws -> Data
}

extension URLSession: HTTPFetching {
    public func data(from url: URL) async throws -> Data {
        try await data(from: url, delegate: nil).0
    }
}

public enum UpdateCheckPolicy {
    public static let interval: TimeInterval = 24 * 60 * 60

    public static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }
}

/// Installs, updates and inspects the separately installed claude-swap tool.
public actor ClaudeSwapManager {
    private static let pypiURL = URL(string: "https://pypi.org/pypi/claude-swap/json")!

    private let runner: any ProcessRunning
    private let locator: any ExecutableLocating
    private let http: any HTTPFetching

    public init(runner: any ProcessRunning, locator: any ExecutableLocating, http: any HTTPFetching) {
        self.runner = runner
        self.locator = locator
        self.http = http
    }

    public func detect() async -> ClaudeSwapInstallState {
        guard let executable = await locator.locate(.cswap) else {
            return .missing(uvAvailable: await locator.locate(.uv) != nil)
        }
        let command = Command(
            executable: executable, arguments: ["--version"], environment: locator.childEnvironment)
        let result: ProcessResult
        do {
            result = try await runner.run(command)
        } catch {
            return .broken(message: error.localizedDescription)
        }
        let stdout = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.exitCode == 0,
            let version = stdout.split(whereSeparator: \.isNewline).first?
                .split(whereSeparator: \.isWhitespace).last
        {
            return .installed(version: String(version))
        }
        let stderr = Self.text(result.stderr)
        let message = !stderr.isEmpty ? stderr : !stdout.isEmpty ? stdout : "cswap exited with status \(result.exitCode)"
        return .broken(message: message)
    }

    /// Installs claude-swap with `uv tool install`, returning its stdout.
    ///
    /// - Parameter onOutputLine: Receives each line of output, stderr's progress included, as it arrives.
    public func install(onOutputLine: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        guard let uv = await locator.locate(.uv) else { throw WaxwaneError.executableNotFound("uv") }
        let arguments = ["tool", "install", "claude-swap"]
        let result = try await runner.run(
            Command(
                executable: uv, arguments: arguments, environment: locator.childEnvironment,
                timeout: .seconds(300)),
            onOutputLine: onOutputLine)
        try Self.requireSuccess(result, command: "uv " + arguments.joined(separator: " "))
        await locator.invalidate()
        return result.stdoutText
    }

    public func latestVersion() async throws -> String {
        let data = try await http.data(from: Self.pypiURL)
        do {
            return try JSONDecoder().decode(PyPIResponse.self, from: data).info.version
        } catch {
            throw WaxwaneError.decoding("PyPI claude-swap: \(error.localizedDescription)")
        }
    }

    public func upgrade() async throws -> UpgradeOutcome {
        let before = try await installedVersion()
        guard let executable = await locator.locate(.cswap) else { throw WaxwaneError.executableNotFound("cswap") }
        let result = try await runner.run(
            Command(
                executable: executable, arguments: ["upgrade"], environment: locator.childEnvironment,
                timeout: .seconds(300)))
        try Self.requireSuccess(result, command: "cswap upgrade")
        // The upgrade can replace the executable, so look for it afresh.
        await locator.invalidate()
        let after = try await installedVersion()
        return before == after
            ? .unchanged(version: after, output: result.stdoutText)
            : .upgraded(from: before, to: after)
    }

    /// Without cswap there's no claude-swap menu bar; a command that fails to run or times out is `.unknown`.
    public func legacyMenuBarStatus() async -> LegacyMenuBarStatus {
        guard let executable = await locator.locate(.cswap) else { return .notInstalled }
        // The command takes about 15 seconds on a real Mac.
        let command = Command(
            executable: executable, arguments: ["menubar", "--service-status"],
            environment: locator.childEnvironment, timeout: .seconds(60))
        guard let result = try? await runner.run(command) else { return .unknown }
        return LegacyMenuBarStatus.parse(result.stdoutText)
    }

    public func uninstallLegacyMenuBar() async throws {
        guard let executable = await locator.locate(.cswap) else { throw WaxwaneError.executableNotFound("cswap") }
        // Like `--service-status`, this is slow on a real Mac.
        let result = try await runner.run(
            Command(
                executable: executable, arguments: ["menubar", "--uninstall-service"],
                environment: locator.childEnvironment, timeout: .seconds(120)))
        try Self.requireSuccess(result, command: "cswap menubar --uninstall-service")
    }

    /// Forgets where the tools were found, and which weren't, so the next lookup searches again.
    public func invalidateLocations() async {
        await locator.invalidate()
    }

    // MARK: Helpers

    private func installedVersion() async throws -> String {
        switch await detect() {
        case .installed(let version):
            return version
        case .missing:
            throw WaxwaneError.executableNotFound("cswap")
        case .broken(let message):
            throw WaxwaneError.commandFailed(command: "cswap --version", message: message)
        }
    }

    private static func requireSuccess(_ result: ProcessResult, command: String) throws {
        guard result.exitCode != 0 else { return }
        let stderr = text(result.stderr)
        throw WaxwaneError.commandFailed(
            command: command, message: stderr.isEmpty ? "exit code \(result.exitCode)" : stderr)
    }

    private static func text(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct PyPIResponse: Decodable {
    struct Info: Decodable { let version: String }
    let info: Info
}
