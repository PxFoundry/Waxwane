import Foundation

/// State of claude-swap's own menu bar service, read from `cswap menubar --service-status`.
public enum LegacyMenuBarStatus: Equatable, Sendable {
    case notInstalled
    /// The status couldn't be read, for example because the command timed out. Treat it as possibly
    /// running.
    case unknown
    case installed(running: Bool, autoSwitchOn: Bool)

    public static func parse(_ text: String) -> LegacyMenuBarStatus {
        var running = false
        var autoSwitchOn = false
        var recognized = false
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Menu bar service is not installed") { return .notInstalled }
            if line.hasPrefix("Menu bar service:") {
                let state = line.dropFirst("Menu bar service:".count).trimmingCharacters(in: .whitespaces)
                recognized = true
                running = state.hasPrefix("running")
            } else if line.hasPrefix("auto-switch:") {
                let value = line.dropFirst("auto-switch:".count).trimmingCharacters(in: .whitespaces)
                recognized = true
                autoSwitchOn = value.hasPrefix("on")
            }
        }
        // Output with neither line, such as nothing at all from a failed command, says nothing.
        guard recognized else { return .unknown }
        return .installed(running: running, autoSwitchOn: autoSwitchOn)
    }
}
