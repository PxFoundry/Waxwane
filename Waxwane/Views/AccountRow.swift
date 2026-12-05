import SwiftUI
import WaxwaneKit

/// One row under "Other accounts". Only Claude rows offer "Switch ›" (spec §8.2, D5).
struct AccountRow: View {
    var row: AccountRowModel
    var onSwitch: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.glyph)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.glyph)
                    .frame(width: 15)
                Text(row.title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let tag = row.pausedTag {
                    Text(tag)
                        .font(Theme.small)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Theme.track, in: Capsule())
                }
                Spacer(minLength: 8)
                if row.showsSwitch {
                    Button("Switch ›", action: onSwitch)
                        .buttonStyle(.plain)
                        .font(Theme.body)
                        .foregroundStyle(Theme.link)
                }
            }
            if let usage = row.usageLine {
                Text(Self.styledUsage(usage))
                    .font(Theme.caption)
                    .padding(.top, 7)
            }
            if let reset = row.resetLine {
                Text(reset)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.top, 5)
            }
            if let chip = row.creditsChip {
                CreditsChip(text: chip)
                    .padding(.top, 6)
            }
            if let note = row.statusNote {
                Text(note)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.attention)
                    .padding(.top, 5)
            }
        }
        .monospacedDigit()
        .opacity(row.isDimmed ? 0.5 : 1)
    }

    /// "5h 16% used · Weekly 33% used", with each segment's leading label dimmer than its value.
    private static func styledUsage(_ line: String) -> AttributedString {
        func run(_ text: String, _ color: Color) -> AttributedString {
            var run = AttributedString(text)
            run.foregroundColor = color
            return run
        }
        var styled = AttributedString()
        for (index, segment) in line.components(separatedBy: " · ").enumerated() {
            if index > 0 { styled += run(" · ", Theme.label) }
            let parts = segment.split(separator: " ", maxSplits: 1).map(String.init)
            guard let label = parts.first else { continue }
            styled += run(label, Theme.label)
            if parts.count > 1 { styled += run(" " + parts[1], Theme.value) }
        }
        return styled
    }
}

#Preview {
    @Previewable @State var model = PreviewFixtures.orbitViewModel(now: .now)
    VStack(alignment: .leading, spacing: 16) {
        ForEach(model.rows) { row in
            AccountRow(row: row, onSwitch: {})
        }
    }
    .frame(width: 352)
    .padding(24)
    .background(Theme.panelBackground)
    .preferredColorScheme(.dark)
}
