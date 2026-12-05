import Foundation

public enum Tool: String, Sendable, CaseIterable {
    case cswap, uv, codex
}

public protocol ExecutableLocating: Sendable {
    func locate(_ tool: Tool) async -> URL?
    func invalidate() async
    /// The environment child processes start from: a `PATH` covering the searched directories, and `HOME`.
    var childEnvironment: [String: String] { get }
}

/// Finds Waxwane's external tools without relying on the GUI process's `PATH` (spec §7.5).
///
/// Search order: the user's override, `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`,
/// then the login shell's `command -v`. Found executables are cached until `invalidate()`
/// or until they stop being executable; misses are not cached.
public actor ExecutableLocator: ExecutableLocating {
    public nonisolated let childEnvironment: [String: String]

    private let homePath: String
    private let searchDirectories: [String]
    private let overrides: @Sendable () -> [String: String]
    private let fileIsExecutable: @Sendable (String) -> Bool
    private let runner: any ProcessRunning
    private var cache: [Tool: URL] = [:]

    /// - Parameters:
    ///   - overrides: User-chosen paths keyed by `Tool.rawValue`.
    public init(
        home: URL,
        overrides: @escaping @Sendable () -> [String: String],
        fileIsExecutable: @escaping @Sendable (String) -> Bool,
        runner: any ProcessRunning
    ) {
        var homePath = home.path(percentEncoded: false)
        if homePath.count > 1, homePath.hasSuffix("/") { homePath.removeLast() }
        let searchDirectories = [homePath + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        let path = searchDirectories + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]

        self.homePath = homePath
        self.searchDirectories = searchDirectories
        self.childEnvironment = ["PATH": path.joined(separator: ":"), "HOME": homePath]
        self.overrides = overrides
        self.fileIsExecutable = fileIsExecutable
        self.runner = runner
    }

    public func locate(_ tool: Tool) async -> URL? {
        if let cached = cache[tool] {
            if fileIsExecutable(cached.path(percentEncoded: false)) { return cached }
            cache[tool] = nil
        }
        guard let path = await search(tool) else { return nil }
        let url = URL(filePath: path)
        cache[tool] = url
        return url
    }

    public func invalidate() {
        cache = [:]
    }

    private func search(_ tool: Tool) async -> String? {
        if let override = overrides()[tool.rawValue], !override.isEmpty {
            let path = expandingTilde(override)
            if fileIsExecutable(path) { return path }
        }
        for directory in searchDirectories {
            let path = directory + "/" + tool.rawValue
            if fileIsExecutable(path) { return path }
        }
        return await askLoginShell(tool)
    }

    private func askLoginShell(_ tool: Tool) async -> String? {
        let command = Command(
            executable: URL(filePath: "/bin/zsh"),
            arguments: ["-lc", "command -v \(tool.rawValue)"],
            environment: childEnvironment)
        guard let result = try? await runner.run(command), result.exitCode == 0 else { return nil }
        // Profile scripts may print before the answer, so take the last line.
        let lastLine = result.stdoutText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n").last
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let path = lastLine, path.hasPrefix("/"), fileIsExecutable(path) else { return nil }
        return path
    }

    private func expandingTilde(_ path: String) -> String {
        if path == "~" { return homePath }
        if path.hasPrefix("~/") { return homePath + path.dropFirst(1) }
        return path
    }
}
