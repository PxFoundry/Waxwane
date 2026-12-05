import Foundation

public struct Snapshot: Sendable, Codable, Hashable {
    public var accounts: [Account]
    public var takenAt: Date

    public init(accounts: [Account], takenAt: Date) {
        self.accounts = accounts
        self.takenAt = takenAt
    }

    public static let empty = Snapshot(accounts: [], takenAt: .distantPast)
}
