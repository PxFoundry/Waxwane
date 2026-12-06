import Foundation
import Observation

/// Turns Start at login on or off, for example through `SMAppService`.
public protocol LoginItemControlling: Sendable {
    func setEnabled(_ on: Bool) throws
    var isEnabled: Bool { get }
    /// False when this build leaves the login item alone, so `isEnabled` says nothing about it.
    var isAvailable: Bool { get }
}

/// What the Settings window shows and changes.
///
/// A change applies to `settings`, and takes effect, before the call returns, so changes made in quick
/// succession build on each other. Saving follows in the background, one save at a time and in order,
/// so an earlier save never overwrites a later change.
@MainActor @Observable
public final class SettingsViewModel {
    /// The auto-switch thresholds claude-swap offers, in percent.
    public static let thresholds = [80, 90, 95, 98]

    public private(set) var settings: WaxwaneSettings
    /// claude-swap's auto-switch threshold; nil until loaded, or while claude-swap is missing.
    public private(set) var threshold: Int?
    public private(set) var codexHomes: [CodexHome] = []
    /// A readable message for the last failed change, cleared when the next change starts.
    public var errorMessage: String?

    private let store: SettingsStore
    private let actions: (any ClaudeAccountActions)?
    private let autoSwitch: AutoSwitchHost
    private let coordinator: UsageCoordinator
    private let codexStore: CodexHomeStore
    private let loginItem: any LoginItemControlling
    /// The most recent save; each save waits for the one before it.
    @ObservationIgnored private var lastSave: Task<Void, Never>?

    public init(
        store: SettingsStore,
        initial: WaxwaneSettings,
        actions: (any ClaudeAccountActions)?,
        autoSwitch: AutoSwitchHost,
        coordinator: UsageCoordinator,
        codexStore: CodexHomeStore,
        loginItem: any LoginItemControlling
    ) {
        self.store = store
        self.settings = initial
        self.actions = actions
        self.autoSwitch = autoSwitch
        self.coordinator = coordinator
        self.codexStore = codexStore
        self.loginItem = loginItem
    }

    /// For the Settings window opening: shows whether Waxwane really starts at login, then loads the
    /// threshold and the Codex homes.
    public func reload() async {
        reconcileStartAtLogin()
        threshold = try? await actions?.autoSwitchThreshold()
        codexHomes = await codexStore.homes()
    }

    // MARK: Settings

    /// Changes the settings with `change`, then applies what changed: the refresh interval, auto-switch
    /// and Start at login. If the login item can't be changed, Start at login alone goes back to what it
    /// was. Returns the save that follows, which only tests need to wait for.
    @discardableResult
    public func update(_ change: (inout WaxwaneSettings) -> Void) -> Task<Void, Never> {
        errorMessage = nil
        let old = settings
        change(&settings)
        if settings.refreshInterval != old.refreshInterval {
            coordinator.setInterval(settings.refreshInterval)
        }
        if settings.autoSwitchEnabled != old.autoSwitchEnabled {
            autoSwitch.setEnabled(settings.autoSwitchEnabled)
        }
        if settings.startAtLogin != old.startAtLogin {
            do {
                try loginItem.setEnabled(settings.startAtLogin)
            } catch {
                settings.startAtLogin = old.startAtLogin
                errorMessage = userMessage(for: error)
            }
        }
        return save()
    }

    @discardableResult
    public func setRefreshInterval(_ interval: RefreshInterval) -> Task<Void, Never> {
        update { $0.refreshInterval = interval }
    }

    @discardableResult
    public func setAutoSwitchEnabled(_ on: Bool) -> Task<Void, Never> {
        update { $0.autoSwitchEnabled = on }
    }

    @discardableResult
    public func setStartAtLogin(_ on: Bool) -> Task<Void, Never> {
        update { $0.startAtLogin = on }
    }

    /// Sets Start at login to whether the login item is registered, which can change outside Waxwane,
    /// as in System Settings. Saved without touching the login item. A build that leaves the login item
    /// alone (see `LoginItemControlling.isAvailable`) keeps the stored preference.
    public func reconcileStartAtLogin() {
        guard loginItem.isAvailable else { return }
        let registered = loginItem.isEnabled
        guard registered != settings.startAtLogin else { return }
        settings.startAtLogin = registered
        save()
    }

    /// Returns once every save started so far has finished.
    func waitForPendingSaves() async {
        await lastSave?.value
    }

    /// Saves once the save before it has finished, writing the settings as they are then.
    @discardableResult
    private func save() -> Task<Void, Never> {
        let previous = lastSave
        let save = Task {
            await previous?.value
            await self.write()
        }
        lastSave = save
        return save
    }

    /// `ClaudeSwapStatusViewModel` owns the update-check fields, so the store keeps its own values for
    /// them and this copy adopts what was saved.
    private func write() async {
        let mine = settings
        do {
            let saved = try await store.update { stored in
                let lastCheck = stored.lastUpdateCheck
                let latest = stored.latestClaudeSwapVersion
                stored = mine
                stored.lastUpdateCheck = lastCheck
                stored.latestClaudeSwapVersion = latest
            }
            settings.lastUpdateCheck = saved.lastUpdateCheck
            settings.latestClaudeSwapVersion = saved.latestClaudeSwapVersion
        } catch {
            errorMessage = userMessage(for: error)
        }
    }

    // MARK: Auto-switch threshold

    /// Sets claude-swap's threshold, then restarts auto-switch if it's running so the engine picks it up.
    public func setThreshold(_ pct: Int) async {
        guard Self.thresholds.contains(pct) else { return }
        errorMessage = nil
        guard let actions else {
            errorMessage = "claude-swap isn't set up"
            return
        }
        do {
            try await actions.setAutoSwitchThreshold(pct)
        } catch {
            errorMessage = userMessage(for: error)
            return
        }
        threshold = pct
        switch autoSwitch.state {
        case .running, .starting: autoSwitch.restart()
        case .off, .blocked, .stopped: break
        }
    }

    // MARK: Codex accounts

    /// A blank name clears the name.
    public func renameCodex(id: String, to name: String) async {
        errorMessage = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await codexStore.rename(id: id, to: trimmed.isEmpty ? nil : trimmed)
        } catch {
            errorMessage = userMessage(for: error)
        }
        codexHomes = await codexStore.homes()
    }

    public func removeCodex(id: String) async {
        errorMessage = nil
        do {
            try await codexStore.remove(id: id)
        } catch {
            errorMessage = userMessage(for: error)
        }
        codexHomes = await codexStore.homes()
        await coordinator.refresh(detail: .full)
    }
}
