import SwiftUI

/// A moon whose lit side grows from the right as `fraction` goes from 0 (new) to 1 (full).
/// With no fraction it is an outline only; `attention` tints the rim.
struct MoonGlyph: View {
    var fraction: Double?
    var attention: Bool

    static let size: CGFloat = 16

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
            let rim = attention ? Theme.attention : Theme.accentSoft

            guard let fraction else {
                context.stroke(Path(ellipseIn: rect), with: .color(rim), lineWidth: 1.25)
                return
            }
            context.fill(Path(ellipseIn: rect), with: .color(Theme.moonDark))
            context.fill(Self.litPath(in: rect, fraction: fraction), with: .color(Theme.accentSoft))
            if attention {
                context.stroke(Path(ellipseIn: rect), with: .color(rim), lineWidth: 1.25)
            }
        }
        .frame(width: Self.size, height: Self.size)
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
    HStack(spacing: 12) {
        MoonGlyph(fraction: nil, attention: false)
        MoonGlyph(fraction: 0, attention: false)
        MoonGlyph(fraction: 0.25, attention: false)
        MoonGlyph(fraction: 0.38, attention: false)
        MoonGlyph(fraction: 0.75, attention: false)
        MoonGlyph(fraction: 1, attention: false)
        MoonGlyph(fraction: 0.5, attention: true)
    }
    .padding()
    .background(Theme.menuBarPill)
}
