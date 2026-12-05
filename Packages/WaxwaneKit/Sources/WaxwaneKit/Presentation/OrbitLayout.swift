/// Picks which account the Orbit panel's hero card shows and orders the rest.
public enum OrbitLayout {
    /// The hero is the active Claude account, else the main Codex account, else the first account.
    /// The others are the remaining Claude accounts by number (unnumbered ones last, in snapshot
    /// order), then the main Codex account, then the other Codex accounts in snapshot order.
    public static func split(_ accounts: [Account]) -> (hero: Account?, others: [Account]) {
        let hero = accounts.first { $0.agent == .claudeCode && $0.isActive }
            ?? accounts.first { $0.id == .codexMain }
            ?? accounts.first
        let rest = accounts.filter { $0.id != hero?.id }

        // `sorted(by:)` isn't stable, so break ties by snapshot position.
        let claude = rest.enumerated()
            .filter { $0.element.agent == .claudeCode }
            .sorted { lhs, rhs in
                switch (lhs.element.claudeNumber, rhs.element.claudeNumber) {
                case let (l?, r?) where l != r: l < r
                case (_?, nil): true
                case (nil, _?): false
                default: lhs.offset < rhs.offset
                }
            }
            .map(\.element)
        let codex = rest.filter { $0.agent == .codex }
        let codexMain = codex.filter { $0.id == .codexMain }
        let codexExtras = codex.filter { $0.id != .codexMain }
        return (hero, claude + codexMain + codexExtras)
    }
}
