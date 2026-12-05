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
        let activeClaude = accounts.first { $0.agent == .claudeCode && $0.isActive }
        let codexMain = accounts.first { $0.id == .codexMain }
        let formatter = UsageFormatter(calendar: .current, locale: .current)

        func used(_ account: Account, _ kind: WindowKind) -> Double? {
            account.window(kind).flatMap { EffectiveWindow.make($0, now: now).usedPercent }
        }

        let primary = activeClaude ?? codexMain
        let glyph = primary.flatMap { used($0, .fiveHour) }.map { min(max($0 / 100, 0), 1) }

        let text: String
        switch mode {
        case .activeClaude:
            text = primary.map { activeText($0) } ?? ""
        case .perAgent:
            text = [activeClaude, codexMain].compactMap { $0 }.compactMap { segment($0) }.joined(separator: "   ")
        }
        return MenuBarPresentation(glyphFraction: glyph, text: text, attention: attention)

        func activeText(_ account: Account) -> String {
            var parts: [String] = []
            if numbers != .weekly, let v = used(account, .fiveHour) {
                parts.append(formatter.percent(display.value(v)) + (display == .used ? " used" : " left"))
            }
            if numbers != .fiveHour, let v = used(account, .weekly) {
                parts.append(formatter.percent(display.value(v)) + (display == .used ? " weekly" : " weekly left"))
            }
            return parts.joined(separator: " · ")
        }

        func segment(_ account: Account) -> String? {
            var values: [String] = []
            if numbers != .weekly, let v = used(account, .fiveHour) {
                values.append(formatter.percent(display.value(v)))
            }
            if numbers != .fiveHour, let v = used(account, .weekly) {
                values.append(formatter.percent(display.value(v)))
            }
            guard !values.isEmpty else { return nil }
            return "\(account.agent.glyph) " + values.joined(separator: " · ")
        }
    }
}
