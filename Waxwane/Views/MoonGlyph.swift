import SwiftUI

/// A moon whose lit side grows from the right as `fraction` goes from 0 (new) to 1 (full).
/// With no fraction it is an outline only; `attention` tints the rim.
///
/// It sits in the menu bar, which is light or dark with the wallpaper and system appearance, so its
/// colours follow the colour scheme: the design's lavender on a dark bar, deeper violet on a light one.
struct MoonGlyph: View {
    var fraction: Double?
    var attention: Bool

    @Environment(\.colorScheme) private var colorScheme

    static let size: CGFloat = 16

    var body: some View {
        let palette = Palette(colorScheme)
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
            let rim = attention ? Theme.attention : palette.rim

            guard let fraction else {
                context.stroke(Path(ellipseIn: rect), with: .color(rim), lineWidth: 1.25)
                return
            }
            context.fill(Path(ellipseIn: rect), with: .color(palette.dark))
            context.fill(Self.litPath(in: rect, fraction: fraction), with: .color(palette.lit))
            if attention {
                context.stroke(Path(ellipseIn: rect), with: .color(rim), lineWidth: 1.25)
            } else if let edge = palette.edge {
                context.stroke(Path(ellipseIn: rect), with: .color(edge), lineWidth: 0.75)
            }
        }
        .frame(width: Self.size, height: Self.size)
    }

    /// The moon's colours on a light or dark menu bar.
    private struct Palette {
        var lit: Color
        var dark: Color
        /// The outline drawn when there's no reading.
        var rim: Color
        /// A fine outline around the whole moon, so a mostly dark moon keeps its shape on a light bar.
        var edge: Color?

        init(_ colorScheme: ColorScheme) {
            switch colorScheme {
            case .light:
                lit = Theme.moonLitOnLight
                dark = Theme.moonDarkOnLight
                rim = Theme.moonLitOnLight
                edge = Theme.moonLitOnLight
            default:
                lit = Theme.accentSoft
                dark = Theme.moonDark
                rim = Theme.accentSoft
                edge = nil
            }
        }
    }

    /// The right-hand limb from top to bottom, then back up along the terminator, a half-ellipse
    /// that sweeps from the right limb (new moon) to the left limb (full moon).
    private static func litPath(in rect: CGRect, fraction: Double) -> Path {
        let f = min(max(fraction, 0), 1)
        let r = rect.width / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let terminatorScale = 1 - 2 * f

        var path = Path()
        path.addArc(center: center, radius: r, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        let steps = 24
        for step in 0...steps {
            // From the bottom (90°) back to the top (-90°).
            let angle = Double.pi / 2 - Double.pi * Double(step) / Double(steps)
            path.addLine(to: CGPoint(
                x: center.x + terminatorScale * r * cos(angle),
                y: center.y + r * sin(angle)))
        }
        path.closeSubpath()
        return path
    }
}

#Preview {
    let moons = HStack(spacing: 12) {
        MoonGlyph(fraction: nil, attention: false)
        MoonGlyph(fraction: 0, attention: false)
        MoonGlyph(fraction: 0.25, attention: false)
        MoonGlyph(fraction: 0.38, attention: false)
        MoonGlyph(fraction: 0.75, attention: false)
        MoonGlyph(fraction: 1, attention: false)
        MoonGlyph(fraction: 0.5, attention: true)
    }
    .padding()
    VStack(spacing: 0) {
        moons
            .background(Theme.menuBarPill)
            .environment(\.colorScheme, .dark)
        moons
            .background(Color(white: 0.93))
            .environment(\.colorScheme, .light)
    }
}
