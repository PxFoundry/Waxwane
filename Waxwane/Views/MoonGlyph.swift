import AppKit
import SwiftUI
#if DEBUG
import os
#endif

/// A moon whose lit side grows from the right as `fraction` goes from 0 (new) to 1 (full).
/// With no fraction it is an outline only; `attention` tints the rim.
///
/// Its colours follow the colour scheme: the design's lavender when dark, deeper violet when light.
/// The menu bar uses `MoonDrawing.menuBarImage`, which picks them as AppKit draws it.
struct MoonGlyph: View {
    var fraction: Double?
    var attention: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        Canvas { context, size in
            context.withCGContext { cg in
                MoonDrawing.draw(
                    in: cg, size: size, fraction: fraction, attention: attention, dark: dark)
            }
        }
        .frame(width: MoonDrawing.size, height: MoonDrawing.size)
    }
}

/// Draws the moon, for `MoonGlyph` and for the menu bar.
enum MoonDrawing {
    static let size: CGFloat = 16

    /// The moon as an image that picks its colours each time AppKit draws it, from the appearance it's
    /// drawn in. In the menu bar that's the status item's own appearance, which follows the wallpaper
    /// behind the menu bar rather than the app's, and AppKit draws the image again when it changes.
    static func menuBarImage(fraction: Double?, attention: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            draw(in: context, size: rect.size, fraction: fraction, attention: attention, dark: dark)
            #if DEBUG
            logDraw(dark: dark)
            #endif
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Draws the moon filling `size`, with a 1 pt margin.
    static func draw(in context: CGContext, size: CGSize, fraction: Double?, attention: Bool, dark: Bool) {
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
        let palette = Palette(dark: dark)
        let disc = CGPath(ellipseIn: rect, transform: nil)
        let rim = attention ? Theme.attention : palette.rim

        context.saveGState()
        defer { context.restoreGState() }

        guard let fraction else {
            stroke(disc, in: context, color: rim, width: 1.25)
            return
        }
        fill(disc, in: context, color: palette.dark)
        fill(litPath(in: rect, fraction: fraction), in: context, color: palette.lit)
        if attention {
            stroke(disc, in: context, color: rim, width: 1.25)
        } else if let edge = palette.edge {
            stroke(disc, in: context, color: edge, width: 0.75)
        }
    }

    /// The moon's colours when drawn dark or light.
    private struct Palette {
        var lit: Color
        var dark: Color
        /// The outline drawn when there's no reading.
        var rim: Color
        /// A fine outline around the whole moon, so a mostly dark moon keeps its shape on a light bar.
        var edge: Color?

        init(dark isDark: Bool) {
            if isDark {
                lit = Theme.accentSoft
                dark = Theme.moonDark
                rim = Theme.accentSoft
                edge = nil
            } else {
                lit = Theme.moonLitOnLight
                dark = Theme.moonDarkOnLight
                rim = Theme.moonLitOnLight
                edge = Theme.moonLitOnLight
            }
        }
    }

    private static func fill(_ path: CGPath, in context: CGContext, color: Color) {
        context.addPath(path)
        context.setFillColor(NSColor(color).cgColor)
        context.fillPath()
    }

    private static func stroke(_ path: CGPath, in context: CGContext, color: Color, width: CGFloat) {
        context.addPath(path)
        context.setStrokeColor(NSColor(color).cgColor)
        context.setLineWidth(width)
        context.strokePath()
    }

    /// The right-hand limb from top to bottom, then back up along the terminator, a half-ellipse
    /// that sweeps from the right limb (new moon) to the left limb (full moon). Symmetric top to
    /// bottom, so it reads the same in flipped and unflipped coordinates.
    private static func litPath(in rect: CGRect, fraction: Double) -> CGPath {
        let f = min(max(fraction, 0), 1)
        let r = rect.width / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let terminatorScale = 1 - 2 * f

        let path = CGMutablePath()
        path.addArc(center: center, radius: r, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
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

    #if DEBUG
    private static let logger = Logger(subsystem: "app.pxfoundry.waxwane", category: "menubar-moon")

    /// Logs the colours a menu bar draw picked beside the status bar windows' own appearance, to check
    /// the two agree: `log show --last 5m --predicate 'category == "menubar-moon"'`.
    private static func logDraw(dark: Bool) {
        let drawing = NSAppearance.currentDrawing().name.rawValue
        guard Thread.isMainThread else {
            logger.notice("moon drew \(dark ? "dark" : "light", privacy: .public) in \(drawing, privacy: .public), off the main thread")
            return
        }
        MainActor.assumeIsolated {
            let statusBars = NSApp.windows
                .filter { String(describing: type(of: $0)).contains("StatusBar") }
                .map { $0.effectiveAppearance.name.rawValue }
                .joined(separator: ", ")
            let app = NSApp.effectiveAppearance.name.rawValue
            logger.notice("moon drew \(dark ? "dark" : "light", privacy: .public) in \(drawing, privacy: .public); status bar windows: \(statusBars, privacy: .public); app: \(app, privacy: .public)")
        }
    }
    #endif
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
