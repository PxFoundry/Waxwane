import Foundation
import Observation

/// Everything the Orbit panel shows, derived from the coordinator, auto-switch host and settings,
/// plus the Claude account actions the panel offers.
@MainActor @Observable
public final class OrbitViewModel {
    /// A readable message for the last failed action, cleared when the next action starts.
    public var actionError: String?
    private var switchingCodex = false

    private let coordinator: UsageCoordinator
    private let actions: (any ClaudeAccountActions)?
    private let codexSwitcher: CodexSwitcher?
    private let onCodexChanged: @MainActor () async -> Void
    private let autoSwitch: AutoSwitchHost
    private let settings: @MainActor () -> WaxwaneSettings
    private let updateSettings: @MainActor ((inout WaxwaneSettings) -> Void) -> Void
    private let claudeSwapState: @MainActor () -> ClaudeSwapInstallState?
    private let updateAvailable: @MainActor () -> String?
    private let appUpdateBadge: @MainActor () -> String?
    private let now: () -> Date
    /// When `panelOpened()` last asked for a refresh.
    @ObservationIgnored private var lastPanelRefresh: Date?
    /// Autoupdating, so dates follow later changes to the locale, time zone and 12/24-hour setting.
    let formatter = UsageFormatter(calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent)

    public init(
        coordinator: UsageCoordinator,
        actions: (any ClaudeAccountActions)?,
        autoSwitch: AutoSwitchHost,
        settings: @escaping @MainActor () -> WaxwaneSettings,
        /// Applies a change to the settings; changes made in quick succession must build on each other.
        updateSettings: @escaping @MainActor ((inout WaxwaneSettings) -> Void) -> Void,
        claudeSwapState: @escaping @MainActor () -> ClaudeSwapInstallState?,
        updateAvailable: @escaping @MainActor () -> String?,
        appUpdateBadge: @escaping @MainActor () -> String? = { nil },
        codexSwitcher: CodexSwitcher? = nil,
        onCodexChanged: @escaping @MainActor () async -> Void = {},
        now: @escaping () -> Date = Date.init
    ) {
        self.coordinator = coordinator
        self.actions = actions
        self.codexSwitcher = codexSwitcher
        self.onCodexChanged = onCodexChanged
        self.autoSwitch = autoSwitch
        self.settings = settings
        self.updateSettings = updateSettings
        self.claudeSwapState = claudeSwapState
        self.updateAvailable = updateAvailable
        self.appUpdateBadge = appUpdateBadge
        self.now = now
    }

    // MARK: Presentation

    public var hero: HeroCardModel? {
        OrbitLayout.split(accounts).hero.map {
            HeroCardModel.make($0, display: settings().displayMode, formatter: formatter, now: now())
        }
    }

    public var rows: [AccountRowModel] {
        let display = settings().displayMode
        let now = now()
        return OrbitLayout.split(accounts).others.map {
            AccountRowModel.make($0, display: display, formatter: formatter, now: now)
        }
    }

    public var statusLine: StatusLine? {
        StatusLine.make(
            autoSwitch: autoSwitch.state,
            claudeSwap: claudeSwapState(),
            claudeError: coordinator.providerErrors[.claudeCode])
    }

    public var footer: FooterModel {
        let settings = settings()
        return FooterModel.make(
            updatedAt: coordinator.oldestUpdate,
            isCached: coordinator.isShowingCachedSnapshot,
            savedAt: savedDataUpdate,
            interval: settings.refreshInterval,
            display: settings.displayMode,
            updateAvailable: updateAvailable(),
            appUpdateBadge: appUpdateBadge(),
            now: now())
    }

    public var isEmpty: Bool { accounts.isEmpty }

    /// The menu bar label, with a warning tint for the attention states of spec §8.1.
    public var menuBar: MenuBarPresentation {
        let settings = settings()
        return MenuBarPresentation.make(
            accounts: accounts,
            mode: settings.menuBarMode,
            numbers: settings.menuBarNumbers,
            display: settings.displayMode,
            attention: (statusLine?.isAttention ?? false) || footer.isStale,
            now: now())
    }

    /// When the oldest saved (not live) data on show was read, if known.
    private var savedDataUpdate: Date? {
        let shown = Set(accounts.map(\.agent))
        return coordinator.updatedAt
            .filter { coordinator.cachedAgents.contains($0.key) && shown.contains($0.key) }
            .values.min()
    }

    private var accounts: [Account] { coordinator.snapshot.accounts }

    // MARK: Actions

    /// Toggles from the display mode the change finds, so two quick toggles toggle twice.
    public func toggleDisplayMode() {
        updateSettings { $0.displayMode = $0.displayMode == .used ? .remaining : .used }
    }

    /// Triggers of `panelOpened()` this close together belong to one opening of the panel.
    static let panelOpeningWindow: TimeInterval = 1

    /// A detailed read, including Codex reset credits, for the panel opening. One opening fires two
    /// triggers close together, appearing and its window becoming key, and only the first refreshes.
    public func panelOpened() async {
        let now = now()
        if let last = lastPanelRefresh, now.timeIntervalSince(last) < Self.panelOpeningWindow { return }
        lastPanelRefresh = now
        await coordinator.refresh(detail: .full)
    }

    public func switchTo(_ id: AccountID) async {
        // Routed on the id, not the snapshot, so a Codex account that has since left the snapshot
        // never reaches the claude-swap path.
        if id.rawValue.hasPrefix("codex:") {
            guard !switchingCodex else { return }
            actionError = nil
            guard let account = accounts.first(where: { $0.id == id && $0.agent == .codex }) else {
                actionError = "That Codex account is no longer listed. Refresh and try again."
                return
            }
            guard let switcher = codexSwitcher, account.canSwitch else {
                actionError = "This Codex account cannot be switched"
                return
            }
            switchingCodex = true
            defer { switchingCodex = false }
            do {
                try await switcher.switchTo(id: String(id.rawValue.dropFirst("codex:".count)))
                await onCodexChanged()
                await coordinator.refresh(detail: .full, afterChange: true)
            } catch let error as CodexSwitcher.DaemonRestartFailed {
                // The accounts did switch; only the daemon restart failed.
                actionError = userMessage(for: error)
                await onCodexChanged()
                await coordinator.refresh(detail: .full, afterChange: true)
            } catch {
                actionError = userMessage(for: error)
                // A failed switch may leave recovery data; let an open Settings window offer it.
                await onCodexChanged()
            }
            return
        }
        await perform(on: id) { try await $0.switchTo(number: $1) }
    }

    public func rotate(_ s: SwitchStrategy) async {
        await perform { try await $0.rotate(s) }
    }

    /// Sets or, for a blank alias, clears the alias; an unchanged alias isn't saved. Aliases starting
    /// with "-" are refused, since cswap would read them as a flag.
    public func setAlias(_ id: AccountID, _ alias: String?) async {
        let trimmed = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        let alias = trimmed?.isEmpty == false ? trimmed : nil
        if actions != nil, let account = accounts.first(where: { $0.id == id && $0.agent == .claudeCode }),
            account.alias == alias
        {
            actionError = nil
            return
        }
        let refusal = alias?.hasPrefix("-") == true ? "Aliases can't start with “-”" : nil
        await perform(on: id, refusal: refusal) { try await $0.setAlias(number: $1, alias: alias) }
    }

    public func toggleDisabled(_ id: AccountID) async {
        let disabled = accounts.first { $0.id == id }?.isDisabled ?? false
        await perform(on: id) { try await $0.setDisabled(number: $1, !disabled) }
    }

    public func remove(_ id: AccountID) async {
        await perform(on: id) { try await $0.remove(number: $1) }
    }

    /// Saves the current Claude Code login again, picking up refreshed credentials.
    public func refreshCredentials() async {
        await perform { try await $0.addCurrentLogin() }
    }

    /// Runs an action on the claude-swap account `id`, then refreshes in full.
    /// A missing claude-swap is reported first, before a `refusal` or an unknown account, since
    /// without it the snapshot has no Claude accounts at all.
    private func perform(
        on id: AccountID, refusal: String? = nil, _ action: (any ClaudeAccountActions, Int) async throws -> Void
    ) async {
        guard actions != nil else {
            actionError = "claude-swap isn't set up"
            return
        }
        if let refusal {
            actionError = refusal
            return
        }
        guard let number = accounts.first(where: { $0.id == id && $0.agent == .claudeCode })?.claudeNumber else {
            actionError = "That account isn't managed by claude-swap"
            return
        }
        await perform { try await action($0, number) }
    }

    /// Runs an action, then refreshes in full; a failure skips the refresh and sets `actionError`.
    private func perform(_ action: (any ClaudeAccountActions) async throws -> Void) async {
        actionError = nil
        guard let actions else {
            actionError = "claude-swap isn't set up"
            return
        }
        do {
            try await action(actions)
        } catch {
            actionError = userMessage(for: error)
            return
        }
        await coordinator.refresh(detail: .full, afterChange: true)
    }
}
