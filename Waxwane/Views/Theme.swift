import SwiftUI

/// Colours and type from `designs/waxwane-orbit.svg`. Waxwane is dark-only (spec D6).
enum Theme {
    // MARK: Palette

    static let panelBackground = Color(hex: 0x211F2A)
    static let card = Color(hex: 0x302B3C)
    static let track = Color(hex: 0x514960)
    static let accent = Color(hex: 0xC9AFF2)
    static let accentSoft = Color(hex: 0xD2B9F1)
    static let textPrimary = Color(hex: 0xEDEBF4)
    static let textStrong = Color(hex: 0xF4F0FA)
    static let textSecondary = Color(hex: 0xBCB4C7)
    static let textTertiary = Color(hex: 0xA99FB5)
    static let divider = Color.white.opacity(0.1)
    /// Only the design mock's menu bar uses this; the real menu bar draws its own background.
    static let menuBarPill = Color(hex: 0x272530)

    // MARK: Design details

    /// Agent glyphs (✳, ◈).
    static let glyph = Color(hex: 0xD8C6EC)
    /// Labels beside a value, such as "5-hour reset" or "5h".
    static let label = Color(hex: 0xD2CADB)
    /// Values beside a label, such as "2h 14m" or "16% used".
    static let value = Color(hex: 0xF2EEF7)
    /// Text buttons: "＋ Add", "Switch ›".
    static let link = Color(hex: 0xC3B4D4)
    /// The moon's unlit side.
    static let moonDark = Color(hex: 0x65587A)
    /// The moon's lit side and outline on a light menu bar, where the design's lavender washes out.
    static let moonLitOnLight = Color(hex: 0x5B4387)
    /// The moon's unlit side on a light menu bar.
    static let moonDarkOnLight = Color(hex: 0xD6CCE4)
    /// Attention states: auto-switch stopped, a stale reading.
    static let attention = Color.orange

    // MARK: Type

    static let eyebrow = Font.system(size: 10)
    static let eyebrowTracking: CGFloat = 1.5
    static let title = Font.system(size: 22)
    static let cardTitle = Font.system(size: 14)
    static let rowTitle = Font.system(size: 13)
    static let body = Font.system(size: 12)
    static let caption = Font.system(size: 11)
    static let ringValue = Font.system(size: 26)
    static let small = Font.system(size: 10.5)
}

extension Color {
    /// A colour from a 0xRRGGBB literal.
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}
