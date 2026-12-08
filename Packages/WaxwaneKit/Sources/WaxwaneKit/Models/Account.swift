import Foundation

public enum AccountStatus: Sendable, Codable, Hashable {
    case ok
    case tokenExpired
    case apiKey
    case keychainUnavailable
    case reloginRequired
    case foreignCredential
    case noCredentials
    case unavailable(message: String?)
    case duplicateOfMain
    case fetchFailed(message: String)
    /// Read from Codex's session logs because `codex app-server` couldn't be reached (spec §7.6).
    case sessionLog

    public var note: String? {
        switch self {
        case .ok: nil
        case .tokenExpired: "token expired, refreshing"
        case .apiKey: "API key, no plan limits"
        case .keychainUnavailable: "Keychain locked"
        case .reloginRequired: "re-login needed"
        case .foreignCredential: "login mismatch, switch to repair"
        case .noCredentials: "no saved login"
        case .unavailable: "usage unavailable"
        case .duplicateOfMain: "Signed in to Codex as this account, remove the extra copy"
        case .fetchFailed: "couldn't read usage"
        case .sessionLog: "from Codex session log"
        }
    }
}

public struct AccountID: RawRepresentable, Sendable, Codable, Hashable {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func claude(number: Int, email: String) -> AccountID {
        AccountID(rawValue: "claude:\(number):\(email)")
    }

    public static let codexMain = AccountID(rawValue: "codex:main")

    public static func codex(homeID: String) -> AccountID {
        AccountID(rawValue: "codex:\(homeID)")
    }
}

public struct Account: Identifiable, Sendable, Codable, Hashable {
    public var id: AccountID
    public var agent: Agent
    public var displayName: String
    /// The claude-swap alias, when one is set; `displayName` falls back to the email name without it.
    public var alias: String?
    public var email: String?
    public var claudeNumber: Int?

    public var isActive: Bool
    public var isDisabled: Bool
    public var canSwitch: Bool
    public var status: AccountStatus

    public var windows: [UsageWindow]
    public var resetCredits: ResetCredits?
    public var extraUsage: ExtraUsage?
    public var planLabel: String?
    public var fetchedAt: Date?

    public init(
        id: AccountID,
        agent: Agent,
        displayName: String,
        alias: String? = nil,
        email: String? = nil,
        claudeNumber: Int? = nil,
        isActive: Bool = false,
        isDisabled: Bool = false,
        canSwitch: Bool = false,
        status: AccountStatus = .ok,
        windows: [UsageWindow] = [],
        resetCredits: ResetCredits? = nil,
        extraUsage: ExtraUsage? = nil,
        planLabel: String? = nil,
        fetchedAt: Date? = nil
    ) {
        self.id = id
        self.agent = agent
        self.displayName = displayName
        self.alias = alias
        self.email = email
        self.claudeNumber = claudeNumber
        self.isActive = isActive
        self.isDisabled = isDisabled
        self.canSwitch = canSwitch
        self.status = status
        self.windows = windows
        self.resetCredits = resetCredits
        self.extraUsage = extraUsage
        self.planLabel = planLabel
        self.fetchedAt = fetchedAt
    }

    public func window(_ kind: WindowKind) -> UsageWindow? {
        windows.first { $0.kind == kind }
    }

    /// Whether the account has a 5-hour or weekly window. One without either, such as a free Codex
    /// plan with only a 30-day window, shows its other windows in their place.
    public var hasStandardWindows: Bool {
        windows.contains { $0.kind == .fiveHour || $0.kind == .weekly }
    }

    /// Whether the account's numbers come from a live read, rather than a session log or a failed read.
    public var isLiveReading: Bool {
        switch status {
        case .sessionLog, .fetchFailed: false
        default: true
        }
    }
}
