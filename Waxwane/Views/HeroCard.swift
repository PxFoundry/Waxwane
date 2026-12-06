import SwiftUI
import WaxwaneKit

/// The Orbit panel's large card for the hero account, with its "•••" actions menu.
struct HeroCard: View {
    var hero: HeroCardModel
    var model: OrbitViewModel

    /// The alias being typed, while renaming.
    @State private var aliasDraft: String?
    @State private var isConfirmingRemove = false
    @FocusState private var aliasFieldFocused: Bool

    static let cornerRadius: CGFloat = 15
    static let padding: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
            HStack(alignment: .center, spacing: 17) {
                ring
                // The design sits the details a little below the ring's centre.
                details.padding(.top, 8)
            }
            .padding(.top, 33)
            extras
            if isConfirmingRemove {
                removeConfirmation
            }
        }
        // The design's 18 pt inset is measured to the text itself; line height adds room above
        // the first line, and the card leaves extra room below the ring.
        .padding(.horizontal, Self.padding)
        .padding(.top, Self.padding - 8)
        .padding(.bottom, Self.padding + 13)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Self.cornerRadius))
    }

    // MARK: Heading

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(hero.glyph)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.glyph)
                    .frame(width: 15)
                Text(hero.agentTitle)
                    .font(Theme.cardTitle)
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 8)
                if hero.agent == .claudeCode {
                    actionsMenu
                }
            }
            if aliasDraft != nil {
                aliasEditor
            } else {
                nameLine
            }
        }
    }

    private var nameLine: some View {
        var line = AttributedString(hero.name)
        if let activeTag = hero.activeTag {
            var active = AttributedString(activeTag)
            active.foregroundColor = Theme.accentSoft
            line += AttributedString(" · ") + active
        }
        if let pausedTag = hero.pausedTag {
            line += AttributedString(" · " + pausedTag)
        }
        return Text(line)
            .font(Theme.body)
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(1)
    }

    private var aliasEditor: some View {
        HStack(spacing: 10) {
            TextField("Alias", text: Binding(get: { aliasDraft ?? "" }, set: { aliasDraft = $0 }))
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.textPrimary)
                .focused($aliasFieldFocused)
                .onSubmit(saveAlias)
                .onExitCommand { aliasDraft = nil }
            Button("Cancel") { aliasDraft = nil }
                .foregroundStyle(Theme.textSecondary)
            Button("Save", action: saveAlias)
                .foregroundStyle(Theme.link)
        }
        .font(Theme.body)
        .buttonStyle(.plain)
        // The editor appears while the "•••" menu is still closing, before the field can take focus,
        // so focus waits for the next turn of the main run loop.
        .onAppear {
            DispatchQueue.main.async { aliasFieldFocused = true }
        }
    }

    private func saveAlias() {
        let alias = aliasDraft
        aliasDraft = nil
        Task { await model.setAlias(hero.id, alias) }
    }

    // MARK: Menu (spec §8.2)

    private var actionsMenu: some View {
        Menu {
            Button("Rename Alias…") {
                isConfirmingRemove = false
                // The alias itself, not the email name shown when there's none.
                aliasDraft = hero.alias ?? ""
            }
            Button(hero.isDisabled ? "Enable for Auto-Switch" : "Disable for Auto-Switch") {
                Task { await model.toggleDisabled(hero.id) }
            }
            Button("Refresh Credentials") {
                Task { await model.refreshCredentials() }
            }
            Divider()
            Button("Rotate") { Task { await model.rotate(.next) } }
            Button("Switch to Best") { Task { await model.rotate(.best) } }
            Button("Next Available") { Task { await model.rotate(.nextAvailable) } }
            Divider()
            Button("Remove…", role: .destructive) {
                aliasDraft = nil
                isConfirmingRemove = true
            }
        } label: {
            Text("•••")
                .font(.system(size: 18))
                .foregroundStyle(Theme.label)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Account actions")
    }

    private var removeConfirmation: some View {
        HStack(spacing: 12) {
            Text("Remove \(hero.name) from claude-swap?")
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("Cancel") { isConfirmingRemove = false }
                .foregroundStyle(Theme.textSecondary)
            Button("Remove") {
                isConfirmingRemove = false
                Task { await model.remove(hero.id) }
            }
            .foregroundStyle(Theme.attention)
        }
        .font(Theme.body)
        .buttonStyle(.plain)
        .padding(.top, 14)
    }

    // MARK: 5-hour ring and weekly bar

    private var ring: some View {
        UsageRing(fraction: hero.ringFraction) {
            VStack(spacing: 1) {
                Text(hero.ringText)
                    .font(Theme.ringValue)
                    .foregroundStyle(Theme.textStrong)
                Text(hero.ringCaption)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            .monospacedDigit()
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            labelledValue("5-hour reset", hero.fiveHourCountdown)
            if let absolute = hero.fiveHourAbsolute {
                Text(absolute)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.top, 5)
            }
            labelledValue(hero.weeklyCaption, hero.weeklyText)
                .padding(.top, 13)
            UsageBar(fraction: hero.weeklyFraction)
                .padding(.top, 7)
            if let resetLine = hero.weeklyResetLine {
                Text(resetLine)
                    .font(Theme.small)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.top, 10)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func labelledValue(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Theme.label)
            Spacer(minLength: 8)
            Text(value).foregroundStyle(Theme.value)
        }
        .font(Theme.body)
    }

    // MARK: Extras

    @ViewBuilder private var extras: some View {
        let lines = [hero.extraUsageLine].compactMap { $0 } + hero.scopedLines
        if hero.creditsChip != nil || !lines.isEmpty || hero.statusNote != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let chip = hero.creditsChip {
                    CreditsChip(text: chip, expiry: hero.creditsExpiry)
                }
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(Theme.small)
                        .foregroundStyle(Theme.textSecondary)
                }
                if let note = hero.statusNote {
                    Text(note)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.attention)
                }
            }
            .monospacedDigit()
            .padding(.top, 16)
        }
    }
}

/// "1 reset available", shown on the hero card and account rows, with the expiry on hover.
struct CreditsChip: View {
    var text: String
    /// "Expires Dec 12", or nil when no expiry is known.
    var expiry: String?

    var body: some View {
        let chip = Text(text)
            .font(Theme.small)
            .foregroundStyle(Theme.accentSoft)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.accent.opacity(0.16), in: Capsule())
        if let expiry {
            chip.help(expiry)
        } else {
            chip
        }
    }
}

#Preview {
    @Previewable @State var model = PreviewFixtures.orbitViewModel(now: .now)
    VStack {
        if let hero = model.hero {
            HeroCard(hero: hero, model: model)
        }
    }
    .frame(width: 352)
    .padding(24)
    .background(Theme.panelBackground)
    .preferredColorScheme(.dark)
}
