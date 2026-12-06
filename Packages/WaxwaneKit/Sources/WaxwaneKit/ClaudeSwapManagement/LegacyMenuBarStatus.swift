import Foundation

/// State of claude-swap's own menu bar service.
public enum LegacyMenuBarStatus: Equatable, Sendable {
    case notInstalled
    /// The status couldn't be read. Treat it as possibly running.
    case unknown
    case installed(running: Bool)
}

/// Reads whether claude-swap's own menu bar service is installed or running.
public protocol LegacyMenuBarProbing: Sendable {
    func status() async -> LegacyMenuBarStatus
}

/// Reads claude-swap's menu bar service straight from launchd and its plist files.
///
/// This deliberately doesn't ask `cswap menubar --service-status`. That command always runs
/// `sfltool dumpbtm` to read the Login Items switch, and on macOS 27 that asks for an administrator's
/// authorization every time, then makes the user wait up to 15 seconds. Waxwane only needs to know
/// whether the service is set up or loaded, which this works out the same way claude-swap does:
/// installed when either of its plists exists or launchd has it loaded.
public struct SystemLegacyMenuBarProbe: LegacyMenuBarProbing {
    /// claude-swap's launchd label for its menu bar service.
    public static let label = "com.cswap.menubar"
    /// `launchctl print` exits with this when the service isn't loaded.
    static let notLoadedExitCode: Int32 = 113

    private let runner: any ProcessRunning
    private let home: URL
    private let uid: uid_t
    private let environment: [String: String]
    private let fileExists: @Sendable (URL) -> Bool

    public init(
        runner: any ProcessRunning,
        home: URL,
        uid: uid_t,
        environment: [String: String],
        fileExists: @escaping @Sendable (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    ) {
        self.runner = runner
        self.home = home
        self.uid = uid
        self.environment = environment
        self.fileExists = fileExists
    }

    /// Where claude-swap keeps the service's plist: in LaunchAgents while it starts at login, and in
    /// its backup folder while it doesn't.
    var plistLocations: [URL] {
        [
            home.appending(path: "Library/LaunchAgents/\(Self.label).plist"),
            home.appending(path: ".claude-swap-backup/\(Self.label).plist"),
        ]
    }

    public func status() async -> LegacyMenuBarStatus {
        let command = Command(
            executable: URL(filePath: "/bin/launchctl"),
            arguments: ["print", "gui/\(uid)/\(Self.label)"],
            environment: environment,
            timeout: .seconds(10))
        guard let result = try? await runner.run(command) else { return .unknown }
        switch result.exitCode {
        case 0:
            return .installed(running: Self.jobState(in: result.stdoutText) == "running")
        case Self.notLoadedExitCode:
            return plistLocations.contains(where: fileExists) ? .installed(running: false) : .notInstalled
        default:
            return .unknown
        }
    }

    /// The job's own `state`, from `launchctl print` output. Nested dictionaries repeat the key, so
    /// only fields indented by exactly one tab count.
    static func jobState(in output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t") else { continue }
            let field = line.trimmingCharacters(in: .whitespaces)
            if field.hasPrefix("state = ") {
                return String(field.dropFirst("state = ".count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}
