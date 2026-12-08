import Foundation

/// What the menu bar label shows: a glyph fill, a text run, and an attention flag.
public struct MenuBarPresentation: Equatable, Sendable {
    public var glyphFraction: Double?
    public var text: String
    public var attention: Bool

    public init(glyphFraction: Double?, text: String, attention: Bool) {
        self.glyphFraction = glyphFraction
        self.text = text
        self.attention = attention
    }

    public static func make(
        accounts: [Account],
        mode: MenuBarMode,
        numbers: MenuBarNumbers,
        display: DisplayMode,
        attention: Bool,
        now: Date
    ) -> MenuBarPresentation {
        let formatter = Self.formatter
        let activeClaude = accounts.first { $0.agent == .claudeCode && $0.isActive }
        let codexMain = accounts.first { $0.id == .codexMain }

        /// The windows to show for an account: those `numbers` asks for, or, for an account with
        /// neither a 5-hour nor a weekly window (a free Codex plan has only a 30-day one), its others.
        func kinds(_ account: Account) -> [WindowKind] {
            guard account.hasStandardWindows else { return account.windows.map(\.kind) }
            var kinds: [WindowKind] = []
            if numbers != .weekly { kinds.append(.fiveHour) }
            if numbers != .fiveHour { kinds.append(.weekly) }
            return kinds
        }

        /// The percentages to show, in the display mode, for the windows with a reading.
        func values(_ account: Account) -> [(kind: WindowKind, text: String)] {
            kinds(account).compactMap { kind in
                used(account, kind).map { (kind, formatter.percent(display.value($0))) }
            }
        }

        func used(_ account: Account, _ kind: WindowKind) -> Double? {
            account.window(kind).flatMap { EffectiveWindow.make($0, now: now).usedPercent }
        }

        let primary = activeClaude ?? codexMain
        // The 5-hour window fills the glyph; an account without standard windows uses its first other one.
        let glyph = primary.flatMap { account in
            used(account, .fiveHour) ?? kinds(account).first { $0 != .weekly }.flatMap { used(account, $0) }
        }.map { min(max($0 / 100, 0), 1) }

        // With nothing to show, such as an active Claude account without windows, the text is empty and
        // only the glyph remains (spec §8.1); another agent's numbers never stand in for it.
        let text: String
        switch mode {
        case .activeClaude:
            text = primary.map(activeText) ?? ""
        case .perAgent:
            text = [activeClaude, codexMain].compactMap { $0 }.compactMap(segment).joined(separator: "   ")
        }
        return MenuBarPresentation(glyphFraction: glyph, text: text, attention: attention)

        func activeText(_ account: Account) -> String {
            func suffix(_ kind: WindowKind) -> String {
                switch kind {
                case .fiveHour: display == .used ? " used" : " left"
                case .weekly: display == .used ? " weekly" : " weekly left"
                case .scoped(let name): display == .used ? " \(name) used" : " \(name) left"
                }
            }
            return values(account).map { $0.text + suffix($0.kind) }.joined(separator: " · ")
        }

        func segment(_ account: Account) -> String? {
            let texts = values(account).map(\.text)
            guard !texts.isEmpty else { return nil }
            return "\(account.agent.glyph) " + texts.joined(separator: " · ")
        }
    }

    /// Only the percentage formatting is used, which doesn't depend on the locale, so one is shared.
    private static let formatter = UsageFormatter(calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent)
}
