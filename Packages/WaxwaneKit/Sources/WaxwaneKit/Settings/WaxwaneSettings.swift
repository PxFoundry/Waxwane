import Foundation

public enum MenuBarMode: String, Codable, Sendable, CaseIterable {
    case activeClaude
    case perAgent
}

public enum MenuBarNumbers: String, Codable, Sendable, CaseIterable {
    case fiveHour
    case weekly
    case both
}

public enum RefreshInterval: Int, Codable, Sendable, CaseIterable {
    case thirty = 30
    case sixty = 60
    case fiveMinutes = 300
}

public struct WaxwaneSettings: Codable, Equatable, Sendable {
    public var menuBarMode: MenuBarMode
    public var menuBarNumbers: MenuBarNumbers
    public var displayMode: DisplayMode
    public var refreshInterval: RefreshInterval
    public var autoSwitchEnabled: Bool
    public var notificationsEnabled: Bool
    public var startAtLogin: Bool
    public var executableOverrides: [String: String]
    public var lastUpdateCheck: Date?
    public var latestClaudeSwapVersion: String?
    public var legacyHandoverDismissed: Bool
    public var hasCompletedFirstLaunch: Bool

    public init(
        menuBarMode: MenuBarMode = .activeClaude,
        menuBarNumbers: MenuBarNumbers = .both,
        displayMode: DisplayMode = .used,
        refreshInterval: RefreshInterval = .sixty,
        autoSwitchEnabled: Bool = false,
        notificationsEnabled: Bool = true,
        startAtLogin: Bool = true,
        executableOverrides: [String: String] = [:],
        lastUpdateCheck: Date? = nil,
        latestClaudeSwapVersion: String? = nil,
        legacyHandoverDismissed: Bool = false,
        hasCompletedFirstLaunch: Bool = false
    ) {
        self.menuBarMode = menuBarMode
        self.menuBarNumbers = menuBarNumbers
        self.displayMode = displayMode
        self.refreshInterval = refreshInterval
        self.autoSwitchEnabled = autoSwitchEnabled
        self.notificationsEnabled = notificationsEnabled
        self.startAtLogin = startAtLogin
        self.executableOverrides = executableOverrides
        self.lastUpdateCheck = lastUpdateCheck
        self.latestClaudeSwapVersion = latestClaudeSwapVersion
        self.legacyHandoverDismissed = legacyHandoverDismissed
        self.hasCompletedFirstLaunch = hasCompletedFirstLaunch
    }

    /// Each key decodes on its own: a missing key, or one with a value this version can't read, falls
    /// back to that setting's default and leaves the others as stored.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys) -> T? {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil
        }
        let d = WaxwaneSettings()
        menuBarMode = value(.menuBarMode) ?? d.menuBarMode
        menuBarNumbers = value(.menuBarNumbers) ?? d.menuBarNumbers
        displayMode = value(.displayMode) ?? d.displayMode
        refreshInterval = value(.refreshInterval) ?? d.refreshInterval
        autoSwitchEnabled = value(.autoSwitchEnabled) ?? d.autoSwitchEnabled
        notificationsEnabled = value(.notificationsEnabled) ?? d.notificationsEnabled
        startAtLogin = value(.startAtLogin) ?? d.startAtLogin
        executableOverrides = value(.executableOverrides) ?? d.executableOverrides
        lastUpdateCheck = value(.lastUpdateCheck)
        latestClaudeSwapVersion = value(.latestClaudeSwapVersion)
        legacyHandoverDismissed = value(.legacyHandoverDismissed) ?? d.legacyHandoverDismissed
        hasCompletedFirstLaunch = value(.hasCompletedFirstLaunch) ?? d.hasCompletedFirstLaunch
    }
}
