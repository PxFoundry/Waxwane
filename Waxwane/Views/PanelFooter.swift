import SwiftUI
import WaxwaneKit

/// Data age, the claude-swap update badge and the Used/Remaining toggle.
struct PanelFooter: View {
    var footer: FooterModel
    var toggleDisplayMode: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(footer.updatedText)
                .foregroundStyle(footer.isStale ? Theme.attention : Theme.textTertiary)
            if let badge = footer.updateBadge {
                Text(badge)
                    .font(Theme.small)
                    .foregroundStyle(Theme.accentSoft)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Theme.accent.opacity(0.16), in: Capsule())
            }
            Spacer(minLength: 8)
            Button(action: toggleDisplayMode) {
                HStack(spacing: 4) {
                    Text(footer.displayLabel)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textTertiary)
        }
        .font(Theme.caption)
        .lineLimit(1)
    }
}

#Preview {
    VStack(spacing: 16) {
        PanelFooter(
            footer: FooterModel(
                updatedText: "Updated just now", displayLabel: "Display: Used", updateBadge: nil, isStale: false),
            toggleDisplayMode: {})
        PanelFooter(
            footer: FooterModel(
                updatedText: "Updated 20m ago · stale", displayLabel: "Display: Remaining",
                updateBadge: "Update available", isStale: true),
            toggleDisplayMode: {})
    }
    .frame(width: 352)
    .padding(24)
    .background(Theme.panelBackground)
    .preferredColorScheme(.dark)
}
