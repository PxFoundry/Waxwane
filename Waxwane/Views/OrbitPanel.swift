import AppKit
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
    /// Opens Sparkle's window for the Waxwane update the footer badge shows.
    var installAppUpdate: () -> Void = {}

    static let width: CGFloat = 400
    static let sideInset: CGFloat = 24
    /// How many other accounts show before the list scrolls. The panel grows with the accounts up to
    /// this many, and stays that tall with more.
    static let visibleRowLimit = 3
    /// The gap above the account list.
    private static let rowsTopPadding: CGFloat = 6
    /// The fade at the bottom of the account list when it scrolls.
    private static let moreRowsFadeHeight: CGFloat = 14
    /// Room kept free between the panel and the bottom of the screen.
    private static let screenMargin: CGFloat = 16

    /// Measured heights: the parts around the account list, and the first `visibleRowLimit` rows. Nil
    /// until measured, when the estimates below stand in.
    @State private var switchingCodex: AccountRowModel?
    @State private var topHeight: CGFloat?
    @State private var visibleRowsHeight: CGFloat?
    @State private var footerHeight: CGFloat?
    @State private var moreAccountsBelow = false

    /// Estimates for the first layout pass. The parts around the list are estimated on the high side
    /// (a hero card with a credits chip and extra lines is about 440 pt with the header); at worst the
    /// list starts a little short and grows once measured.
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
        .alert("Switch Codex account?", isPresented: Binding(
            get: { switchingCodex != nil }, set: { if !$0 { switchingCodex = nil } }), presenting: switchingCodex
        ) { row in
            Button("Switch") { Task { await model.switchTo(row.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Quit Codex and close all Codex terminal and editor sessions before switching. A running session can refresh a login during the switch and sign an account out. Reopen Codex after the switch finishes.")
        }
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

            PanelFooter(
                footer: model.footer, toggleDisplayMode: model.toggleDisplayMode,
                installAppUpdate: installAppUpdate, openClaudeSwapSettings: openSettings)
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
            // Show the total when the list exceeds its usual row limit.
            if model.rows.count > Self.visibleRowLimit {
                Text("\(model.rows.count)")
                    .font(Theme.body)
                    .foregroundStyle(Theme.textTertiary)
            }
            Spacer()
            Button("＋ Add") { openAddAccount(nil) }
                .buttonStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.link)
        }
    }

    /// The tallest the account list may be so the whole panel still fits on the screen, for a small
    /// display or a long list of notices.
    private var rowsScreenLimit: CGFloat {
        let screen = (NSScreen.main?.visibleFrame.height ?? 900) - Self.screenMargin
        let top = topHeight ?? Self.estimatedTopHeight
        let footer = footerHeight ?? Self.estimatedFooterHeight
        return max(0, screen - top - footer - Self.rowsTopPadding)
    }

    /// The account list is exactly as tall as its first `visibleRowLimit` rows, so the panel grows with
    /// up to that many accounts and scrolls through any more. Before the rows are measured, an
    /// estimate from their count sizes the list.
    private var accountList: some View {
        let shown = Array(model.rows.prefix(Self.visibleRowLimit))
        let more = Array(model.rows.dropFirst(Self.visibleRowLimit))
        let height = visibleRowsHeight ?? CGFloat(shown.count) * Self.estimatedRowHeight
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { accountRow($0) }
                }
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { visibleRowsHeight = $0 }
                ForEach(more) { accountRow($0) }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY < geometry.contentSize.height - 1
        } action: { _, hasMoreBelow in
            moreAccountsBelow = hasMoreBelow
        }
        // Keep the rows aligned with the header; the hint below indicates overflow instead.
        .scrollIndicators(.never)
        .frame(height: min(height, rowsScreenLimit))
        .overlay(alignment: .bottom) {
            if moreAccountsBelow {
                LinearGradient(colors: [Theme.panelBackground.opacity(0), Theme.panelBackground], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.moreRowsFadeHeight)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if moreAccountsBelow {
                Label("Scroll for more accounts", systemImage: "chevron.down")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .offset(y: 18)
                    .allowsHitTesting(false)
            }
        }
    }

    private func accountRow(_ row: AccountRowModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            AccountRow(row: row) {
                if row.id.rawValue.hasPrefix("codex:") {
                    switchingCodex = row
                } else {
                    Task { await model.switchTo(row.id) }
                }
            }
            .padding(.top, 15)
            .padding(.bottom, 11)
            Rectangle()
                .fill(Theme.divider)
                .frame(height: 1)
        }
    }

    /// "Add your first account", with a button for each agent (spec §8.2).
    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("Add your first account")
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.textPrimary)
            HStack(spacing: 10) {
                addButton(for: .claudeCode)
                addButton(for: .codex)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: HeroCard.cornerRadius))
    }

    private func addButton(for agent: Agent) -> some View {
        Button { openAddAccount(agent) } label: {
            HStack(spacing: 6) {
                Text(agent.glyph)
                Text(agent.addAccountTitle)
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
