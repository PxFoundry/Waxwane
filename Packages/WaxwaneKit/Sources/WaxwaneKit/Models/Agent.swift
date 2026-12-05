public enum Agent: String, CaseIterable, Sendable, Codable, CodingKeyRepresentable, Hashable {
    case claudeCode
    case codex

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }

    public var shortName: String {
        switch self {
        case .claudeCode: "Claude"
        case .codex: "Codex"
        }
    }

    public var glyph: String {
        switch self {
        case .claudeCode: "✳"
        case .codex: "◈"
        }
    }
}
