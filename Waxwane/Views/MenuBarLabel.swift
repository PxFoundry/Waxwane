import SwiftUI
import WaxwaneKit

/// The menu bar item: the moon glyph, then the usage text.
struct MenuBarLabel: View {
    var presentation: MenuBarPresentation

    var body: some View {
        HStack(spacing: 4) {
            moon
            if !presentation.text.isEmpty {
                Text(presentation.text)
            }
        }
        .monospacedDigit()
    }

    /// A menu bar label only draws images and text, so the glyph is rendered to an image first.
    private var moon: Image {
        let renderer = ImageRenderer(content: MoonGlyph(
            fraction: presentation.glyphFraction, attention: presentation.attention))
        renderer.scale = 2
        guard let image = renderer.nsImage else { return Image(systemName: "moon") }
        image.isTemplate = false
        return Image(nsImage: image)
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
