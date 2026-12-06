import SwiftUI
import WaxwaneKit

/// Data age, the claude-swap update badge and the Used/Remaining toggle.
struct PanelFooter: View {
    var footer: FooterModel
    var toggleDisplayMode: () -> Void

    var body: some View {
        // The badge sits beside the age when there's room, and on its own line when there isn't, so
        // nothing gets cut off.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                updated
                badge
                Spacer(minLength: 8)
                displayToggle
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    updated
                    Spacer(minLength: 8)
                    displayToggle
                }
                badge
            }
        }
        .font(Theme.caption)
        .lineLimit(1)
    }

    private var updated: some View {
        Text(footer.updatedText)
            .foregroundStyle(footer.isStale ? Theme.attention : Theme.textTertiary)
            .fixedSize()
    }

    @ViewBuilder private var badge: some View {
        if let badge = footer.updateBadge {
            Text(badge)
                .font(Theme.small)
                .foregroundStyle(Theme.accentSoft)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Theme.accent.opacity(0.16), in: Capsule())
                .fixedSize()
        }
    }

    private var displayToggle: some View {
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
        .fixedSize()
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
                updateBadge: "cswap Update Available", isStale: true),
            toggleDisplayMode: {})
    }
    .frame(width: 352)
    .padding(24)
    .background(Theme.panelBackground)
    .preferredColorScheme(.dark)
}
