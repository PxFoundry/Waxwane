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

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WaxwaneSettings()
        menuBarMode = try c.decodeIfPresent(MenuBarMode.self, forKey: .menuBarMode) ?? d.menuBarMode
        menuBarNumbers = try c.decodeIfPresent(MenuBarNumbers.self, forKey: .menuBarNumbers) ?? d.menuBarNumbers
        displayMode = try c.decodeIfPresent(DisplayMode.self, forKey: .displayMode) ?? d.displayMode
        refreshInterval = try c.decodeIfPresent(RefreshInterval.self, forKey: .refreshInterval) ?? d.refreshInterval
        autoSwitchEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSwitchEnabled) ?? d.autoSwitchEnabled
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? d.notificationsEnabled
        startAtLogin = try c.decodeIfPresent(Bool.self, forKey: .startAtLogin) ?? d.startAtLogin
        executableOverrides = try c.decodeIfPresent([String: String].self, forKey: .executableOverrides) ?? d.executableOverrides
        lastUpdateCheck = try c.decodeIfPresent(Date.self, forKey: .lastUpdateCheck)
        latestClaudeSwapVersion = try c.decodeIfPresent(String.self, forKey: .latestClaudeSwapVersion)
        legacyHandoverDismissed = try c.decodeIfPresent(Bool.self, forKey: .legacyHandoverDismissed) ?? d.legacyHandoverDismissed
        hasCompletedFirstLaunch = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedFirstLaunch) ?? d.hasCompletedFirstLaunch
    }
}
