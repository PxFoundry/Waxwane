import Foundation
import Observation

/// Turns Start at login on or off, for example through `SMAppService`.
public protocol LoginItemControlling: Sendable {
    func setEnabled(_ on: Bool) throws
    var isEnabled: Bool { get }
}

/// What the Settings window shows and changes. Each change is saved through the store, then applied.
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

    /// Loads the threshold and the Codex homes.
    public func reload() async {
        threshold = try? await actions?.autoSwitchThreshold()
        codexHomes = await codexStore.homes()
    }

    // MARK: Settings

    /// Saves `new`, then applies what changed: the refresh interval, auto-switch and Start at login.
    /// If the login item can't be changed, that setting goes back to what it was.
    public func update(_ new: WaxwaneSettings) async {
        errorMessage = nil
        let old = settings
        settings = new
        await save()
        if new.refreshInterval != old.refreshInterval {
            coordinator.setInterval(new.refreshInterval)
        }
        if new.autoSwitchEnabled != old.autoSwitchEnabled {
            autoSwitch.setEnabled(new.autoSwitchEnabled)
        }
        if new.startAtLogin != old.startAtLogin {
            do {
                try loginItem.setEnabled(new.startAtLogin)
            } catch {
                settings.startAtLogin = old.startAtLogin
                await save()
                errorMessage = userMessage(for: error)
            }
        }
    }

    public func setRefreshInterval(_ interval: RefreshInterval) async {
        var new = settings
        new.refreshInterval = interval
        await update(new)
    }

    public func setAutoSwitchEnabled(_ on: Bool) async {
        var new = settings
        new.autoSwitchEnabled = on
        await update(new)
    }

    public func setStartAtLogin(_ on: Bool) async {
        var new = settings
        new.startAtLogin = on
        await update(new)
    }

    /// `ClaudeSwapStatusViewModel` owns the update-check fields, so the store keeps its own values for
    /// them and this copy adopts what was saved.
    private func save() async {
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
