import SwiftUI

/// Offers, in the panel's status area, to turn off claude-swap's own menu bar so Waxwane can run
/// auto-switch (spec §7.4). "Turn off" is the user's confirmation.
struct LegacyHandoverPrompt: View {
    var isBusy: Bool
    /// Why the last "Turn off" failed, if it did.
    var error: String?
    var turnOff: () -> Void
    var notNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Turn off claude-swap's menu bar?")
                .font(Theme.body)
                .foregroundStyle(Theme.textPrimary)
            Text("This stops claude-swap's own menu bar app and its auto-switch, so Waxwane can run auto-switch instead.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text("Couldn't turn it off: \(error)")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 14) {
                Spacer()
                Button("Not now", action: notNow)
                    .foregroundStyle(Theme.textSecondary)
                Button("Turn off", action: turnOff)
                    .foregroundStyle(Theme.link)
                    .disabled(isBusy)
            }
            .buttonStyle(.plain)
            .font(Theme.body)
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
    }
}

#Preview {
    LegacyHandoverPrompt(isBusy: false, error: nil, turnOff: {}, notNow: {})
        .padding()
        .frame(width: 400)
        .background(Theme.panelBackground)
        .preferredColorScheme(.dark)
}

#Preview("Turn off failed") {
    LegacyHandoverPrompt(isBusy: false, error: "Permission denied", turnOff: {}, notNow: {})
        .padding()
        .frame(width: 400)
        .background(Theme.panelBackground)
        .preferredColorScheme(.dark)
}
