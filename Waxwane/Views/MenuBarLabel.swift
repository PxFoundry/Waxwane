import SwiftUI
import WaxwaneKit

/// The menu bar item: the moon glyph, then the usage text.
struct MenuBarLabel: View {
    var presentation: MenuBarPresentation

    var body: some View {
        HStack(spacing: 4) {
            // A menu bar label only draws images and text, so the glyph is an image. It keeps its own
            // colours rather than being a template, and picks them as AppKit draws it.
            Image(nsImage: MoonDrawing.menuBarImage(
                fraction: presentation.glyphFraction, attention: presentation.attention))
            if !presentation.text.isEmpty {
                Text(presentation.text)
            }
        }
        .monospacedDigit()
    }
}

#Preview {
    VStack(alignment: .leading, spacing: 8) {
        MenuBarLabel(presentation: MenuBarPresentation(
            glyphFraction: 0.38, text: "38% used · 62% weekly", attention: false))
        MenuBarLabel(presentation: MenuBarPresentation(
            glyphFraction: 0.38, text: "✳ 38% · 62%   ◈ 29% · 48%", attention: true))
        MenuBarLabel(presentation: MenuBarPresentation(glyphFraction: nil, text: "", attention: false))
    }
    .padding()
    .background(Theme.menuBarPill)
    .preferredColorScheme(.dark)
}
