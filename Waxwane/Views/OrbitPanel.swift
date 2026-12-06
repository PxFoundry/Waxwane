import SwiftUI
import WaxwaneKit

/// The menu bar panel (spec §8.2, `designs/waxwane-orbit.svg`).
struct OrbitPanel: View {
    var model: OrbitViewModel
    var openSettings: () -> Void
    /// Opens Add Account at the given agent's first step, or at choosing an agent when nil.
    var openAddAccount: (Agent?) -> Void
    /// Handles "Restart" on the status line. Without it, Restart opens Settings too.
    var onStatusAction: ((StatusAction) -> Void)?
    /// The offer to turn off claude-swap's own menu bar, shown under the status line while set.
    var legacyHandover: LegacyHandoverPrompt?

    static let width: CGFloat = 400
    static let maxHeight: CGFloat = 640
    static let sideInset: CGFloat = 24
    /// The gap above the account list.
    private static let rowsTopPadding: CGFloat = 6

    /// Measured heights of the parts around the account list, which scrolls once the panel would pass
    /// `maxHeight`. Nil until measured, when the estimates below stand in.
    @State private var topHeight: CGFloat?
    @State private var rowsHeight: CGFloat?
    @State private var footerHeight: CGFloat?

    /// Estimates for the first layout pass. The parts around the list are estimated on the high side
    /// (a hero card with a credits chip and extra lines is about 440 pt with the header), so that pass
    /// fits within `maxHeight`; at worst the list starts a little short and grows once measured.
    private static let estimatedTopHeight: CGFloat = 440
    private static let estimatedFooterHeight: CGFloat = 70
    private static let estimatedRowHeight: CGFloat = 95

    var body: some View {
        // Redraws as each minute starts, so countdowns stay current while the panel is open.
        TimelineView(.everyMinute) { _ in
            content
        }
        .frame(width: Self.width)
        .background(Theme.panelBackground)
        .preferredColorScheme(.dark)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                notices
                if let hero = model.hero {
                    HeroCard(hero: hero, model: model)
                        // A different hero account starts without a half-finished rename or removal.
                        .id(hero.id)
                        .padding(.top, 18)
                    otherAccountsHeader
                        .padding(.top, 24)
                } else {
                    emptyState
                        .padding(.top, 19)
                }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { topHeight = $0 }

            if !model.rows.isEmpty {
                accountList
                    .padding(.top, Self.rowsTopPadding)
            }

            PanelFooter(footer: model.footer, toggleDisplayMode: model.toggleDisplayMode)
                .padding(.top, 21)
                .padding(.bottom, 22)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { footerHeight = $0 }
        }
        .padding(.horizontal, Self.sideInset)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("WAXWANE")
                    .font(Theme.eyebrow)
                    .tracking(Theme.eyebrowTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.textSecondary)
                Text("Your accounts")
                    .font(Theme.title)
                    .foregroundStyle(Theme.textPrimary)
            }
            Spacer()
            Button(action: openSettings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
        .padding(.top, 26)
    }

    /// The status line and the last action's error, under the header.
    @ViewBuilder private var notices: some View {
        if let status = model.statusLine {
            statusLine(status)
                .padding(.top, 10)
        }
        if let legacyHandover {
            legacyHandover
                .padding(.top, 10)
        }
        if let error = model.actionError {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(error)
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 8)
                Button {
                    model.actionError = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .font(Theme.caption)
            .padding(.top, 10)
        }
    }

    @ViewBuilder private func statusLine(_ status: StatusLine) -> some View {
        let text = Text(status.text)
            .font(Theme.caption)
            .foregroundStyle(status.isAttention ? Theme.attention : Theme.textSecondary)
        if let action = status.action {
            Button { perform(action) } label: { text }
                .buttonStyle(.plain)
        } else {
            text
        }
    }

    private func perform(_ action: StatusAction) {
        switch action {
        case .setUpClaudeSwap, .openSettings:
            openSettings()
        case .restartAutoSwitch:
            if let onStatusAction {
                onStatusAction(action)
            } else {
                openSettings()
            }
        }
    }

    // MARK: Accounts

    private var otherAccountsHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Other accounts")
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Button("＋ Add") { openAddAccount(nil) }
                .buttonStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.link)
        }
    }

    /// The height left for the account list once the rest of the panel is in.
    private var rowsAvailableHeight: CGFloat {
        let top = topHeight ?? Self.estimatedTopHeight
        let footer = footerHeight ?? Self.estimatedFooterHeight
        return max(0, Self.maxHeight - top - footer - Self.rowsTopPadding)
    }

    /// The rows, as tall as they are up to the room left, scrolling beyond it. Before the rows are
    /// measured, an estimate from their count sizes the list, so the first pass is neither empty nor
    /// taller than the panel.
    private var accountList: some View {
        let height = rowsHeight ?? CGFloat(model.rows.count) * Self.estimatedRowHeight
        return ScrollView {
            rows
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { rowsHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(height, rowsAvailableHeight))
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.rows) { row in
                AccountRow(row: row) {
                    Task { await model.switchTo(row.id) }
                }
                .padding(.top, 15)
                .padding(.bottom, 11)
                Rectangle()
                    .fill(Theme.divider)
                    .frame(height: 1)
            }
        }
    }

    /// "Add your first account", with a button for each agent (spec §8.2).
    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("Add your first account")
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.textPrimary)
            HStack(spacing: 10) {
                addButton("Add Claude account", agent: .claudeCode)
                addButton("Add Codex account", agent: .codex)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: HeroCard.cornerRadius))
    }

    private func addButton(_ title: String, agent: Agent) -> some View {
        Button { openAddAccount(agent) } label: {
            HStack(spacing: 6) {
                Text(agent.glyph)
                Text(title)
            }
            .font(Theme.body)
            .foregroundStyle(Theme.panelBackground)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Theme.accent, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    @Previewable @State var model = PreviewFixtures.orbitViewModel(now: .now)
    OrbitPanel(model: model, openSettings: {}, openAddAccount: { _ in })
}
