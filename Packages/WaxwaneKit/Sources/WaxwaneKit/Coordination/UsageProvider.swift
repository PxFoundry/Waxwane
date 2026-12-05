public enum FetchDetail: Sendable {
    case background, full
}

public protocol UsageProvider: Sendable {
    var agent: Agent { get }
    func accounts(detail: FetchDetail) async throws -> [Account]
}
