import SwiftUI
import WaxwaneKit

/// Data age, the Waxwane and claude-swap update badges, and the Used/Remaining toggle.
struct PanelFooter: View {
    var footer: FooterModel
    var toggleDisplayMode: () -> Void
    /// Opens Sparkle's window for the Waxwane update.
    var installAppUpdate: () -> Void = {}
    /// Opens Settings, where claude-swap is updated.
    var openClaudeSwapSettings: () -> Void = {}

    var body: some View {
        // The badges sit beside the age when there's room, and on their own line when there isn't, so
        // nothing gets cut off.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                updated
                badges
                Spacer(minLength: 8)
                displayToggle
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    updated
                    Spacer(minLength: 8)
                    displayToggle
                }
                HStack(spacing: 6) { badges }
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

    @ViewBuilder private var badges: some View {
        if let badge = footer.appUpdateBadge {
            badgeButton(badge, action: installAppUpdate)
        }
        if let badge = footer.updateBadge {
            badgeButton(badge, action: openClaudeSwapSettings)
        }
    }

    private func badgeButton(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(Theme.small)
                .foregroundStyle(Theme.accentSoft)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Theme.accent.opacity(0.16), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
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
                updateBadge: "cswap Update Available", appUpdateBadge: "Waxwane Update Available", isStale: true),
            toggleDisplayMode: {})
    }
    .frame(width: 352)
    .padding(24)
    .background(Theme.panelBackground)
    .preferredColorScheme(.dark)
}
