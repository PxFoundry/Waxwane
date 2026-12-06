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

        /// The percentages `numbers` asks for, in the display mode, for the windows with a reading.
        func values(_ account: Account) -> [(kind: WindowKind, text: String)] {
            var kinds: [WindowKind] = []
            if numbers != .weekly { kinds.append(.fiveHour) }
            if numbers != .fiveHour { kinds.append(.weekly) }
            return kinds.compactMap { kind in
                used(account, kind).map { (kind, formatter.percent(display.value($0))) }
            }
        }

        func used(_ account: Account, _ kind: WindowKind) -> Double? {
            account.window(kind).flatMap { EffectiveWindow.make($0, now: now).usedPercent }
        }

        let primary = activeClaude ?? codexMain
        let glyph = primary.flatMap { used($0, .fiveHour) }.map { min(max($0 / 100, 0), 1) }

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
            let suffixes: [WindowKind: String] =
                display == .used ? [.fiveHour: " used", .weekly: " weekly"] : [.fiveHour: " left", .weekly: " weekly left"]
            return values(account).map { $0.text + (suffixes[$0.kind] ?? "") }.joined(separator: " · ")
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
