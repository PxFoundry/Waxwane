import Foundation

public enum WindowKind: Sendable, Codable, Hashable {
    case fiveHour
    case weekly
    case scoped(name: String)
}

public struct UsageWindow: Sendable, Codable, Hashable {
    public var kind: WindowKind
    public var usedPercent: Double?
    public var resetsAt: Date?

    public init(kind: WindowKind, usedPercent: Double? = nil, resetsAt: Date? = nil) {
        self.kind = kind
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }
}

public struct ResetCredit: Sendable, Codable, Hashable {
    public var id: String
    public var title: String?
    public var expiresAt: Date?

    public init(id: String, title: String? = nil, expiresAt: Date? = nil) {
        self.id = id
        self.title = title
        self.expiresAt = expiresAt
    }
}

public struct ResetCredits: Sendable, Codable, Hashable {
    public var availableCount: Int
    public var credits: [ResetCredit]

    public init(availableCount: Int, credits: [ResetCredit] = []) {
        self.availableCount = availableCount
        self.credits = credits
    }
}

public struct ExtraUsage: Sendable, Codable, Hashable {
    public var usedPercent: Double
    public var used: Double
    public var limit: Double?
    public var currency: String
    public var resetsAt: Date?

    public init(usedPercent: Double, used: Double, limit: Double? = nil, currency: String, resetsAt: Date? = nil) {
        self.usedPercent = usedPercent
        self.used = used
        self.limit = limit
        self.currency = currency
        self.resetsAt = resetsAt
    }
}
