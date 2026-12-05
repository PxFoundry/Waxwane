import Foundation

// Decodable mirrors of `codex app-server` results (verified against Codex 0.173.0).
// Unknown keys are ignored.

/// The result of `account/read`. `account` is nil when the home isn't signed in.
public struct CodexAccountRead: Decodable, Sendable {
    public var account: Account?

    public struct Account: Decodable, Sendable {
        public var email: String?
        public var planType: String?
        public var type: String?
        public var workspaceName: String?
    }
}

/// The result of `account/rateLimits/read`.
public struct CodexRateLimitsRead: Decodable, Sendable {
    public var rateLimits: Snapshot
    public var rateLimitResetCredits: Credits?

    public struct Snapshot: Decodable, Sendable {
        public var primary: Window?
        public var secondary: Window?
        public var planType: String?
    }

    public struct Window: Decodable, Sendable {
        public var usedPercent: Int
        public var windowDurationMins: Int?
        /// Unix seconds.
        public var resetsAt: Int?
    }

    public struct Credits: Decodable, Sendable {
        public var availableCount: Int
        public var credits: [Credit]?
    }

    public struct Credit: Decodable, Sendable {
        public var id: String
        public var title: String?
        /// Unix seconds.
        public var expiresAt: Int?
    }
}

/// Params for `account/rateLimits/read`.
public struct CodexRateLimitsParams: Encodable, Sendable, Equatable {
    public var excludeResetCreditDetails: Bool

    public init(excludeResetCreditDetails: Bool) {
        self.excludeResetCreditDetails = excludeResetCreditDetails
    }
}

/// Params for methods that take none; encodes as `{}`.
public struct EmptyParams: Encodable, Sendable, Equatable {
    public init() {}
}
