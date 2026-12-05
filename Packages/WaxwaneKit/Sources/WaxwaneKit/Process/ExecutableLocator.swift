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
/// or until they stop being executable. The login shell is asked once: a miss there is remembered
/// for `shellMissLifetime` or until `invalidate()`, while the override and directories are still
/// checked on every lookup.
public actor ExecutableLocator: ExecutableLocating {
    /// How long a tool the login shell couldn't find is not asked about again.
    static let shellMissLifetime: TimeInterval = 10 * 60

    public nonisolated let childEnvironment: [String: String]

    private let homePath: String
    private let searchDirectories: [String]
    private let overrides: @Sendable () -> [String: String]
    private let fileIsExecutable: @Sendable (String) -> Bool
    private let runner: any ProcessRunning
    private let now: @Sendable () -> Date
    private var cache: [Tool: URL] = [:]
    /// When the login shell last failed to find each tool.
    private var shellMisses: [Tool: Date] = [:]
    /// Bumped by `invalidate()`, so a lookup that started before it doesn't record what it found.
    private var generation = 0

    /// - Parameters:
    ///   - overrides: User-chosen paths keyed by `Tool.rawValue`.
    public init(
        home: URL,
        overrides: @escaping @Sendable () -> [String: String],
        fileIsExecutable: @escaping @Sendable (String) -> Bool,
        runner: any ProcessRunning,
        now: @escaping @Sendable () -> Date = Date.init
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
        self.now = now
    }

    public func locate(_ tool: Tool) async -> URL? {
        if let cached = cache[tool] {
            if fileIsExecutable(cached.path(percentEncoded: false)) { return cached }
            cache[tool] = nil
        }
        let generation = generation
        guard let path = await search(tool, generation: generation) else { return nil }
        let url = URL(filePath: path)
        if generation == self.generation { cache[tool] = url }
        return url
    }

    public func invalidate() {
        cache = [:]
        shellMisses = [:]
        generation += 1
    }

    /// Records a login-shell miss only if no `invalidate()` has happened since `generation`.
    private func search(_ tool: Tool, generation: Int) async -> String? {
        if let override = overrides()[tool.rawValue], !override.isEmpty {
            let path = expandingTilde(override)
            if fileIsExecutable(path) { return path }
        }
        for directory in searchDirectories {
            let path = directory + "/" + tool.rawValue
            if fileIsExecutable(path) { return path }
        }
        if let miss = shellMisses[tool], now().timeIntervalSince(miss) < Self.shellMissLifetime { return nil }
        let path = await askLoginShell(tool)
        // The actor is re-entered while the shell runs; an `invalidate()` meanwhile wins.
        guard generation == self.generation else { return path }
        shellMisses[tool] = path == nil ? now() : nil
        return path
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
