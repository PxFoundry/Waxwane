import Foundation

public struct Snapshot: Sendable, Codable, Hashable {
    public var accounts: [Account]
    public var takenAt: Date
    /// When each agent's accounts were last read live. An agent is absent when none of its accounts
    /// holds a live reading, and in caches written before this was stored.
    public var updatedAt: [Agent: Date]

    public init(accounts: [Account], takenAt: Date, updatedAt: [Agent: Date] = [:]) {
        self.accounts = accounts
        self.takenAt = takenAt
        self.updatedAt = updatedAt
    }

    public static let empty = Snapshot(accounts: [], takenAt: .distantPast)

    private enum CodingKeys: String, CodingKey { case accounts, takenAt, updatedAt }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try container.decode([Account].self, forKey: .accounts)
        takenAt = try container.decode(Date.self, forKey: .takenAt)
        updatedAt = try container.decodeIfPresent([Agent: Date].self, forKey: .updatedAt) ?? [:]
    }
}
