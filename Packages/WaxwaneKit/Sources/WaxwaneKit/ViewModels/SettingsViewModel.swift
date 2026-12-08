import Foundation
import Observation

/// Turns Start at login on or off, for example through `SMAppService`.
public protocol LoginItemControlling: Sendable {
    func setEnabled(_ on: Bool) throws
    var isEnabled: Bool { get }
    /// False when this build leaves the login item alone, so `isEnabled` says nothing about it.
    var isAvailable: Bool { get }
    /// Registered, but waiting for the user to allow it in System Settings.
    var requiresApproval: Bool { get }
    /// Opens Login Items in System Settings, where the user can allow it.
    func openSystemSettings()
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
    /// claude-swap's auto-switch threshold; nil until loaded, or when it couldn't be read.
    public private(set) var threshold: Int?
    /// Why there's no threshold to show: nil while it loads and once it's read.
    public var thresholdNote: String? {
        switch thresholdRead {
        case .loading, .read: nil
        case .claudeSwapMissing: "Needs claude-swap"
        case .failed: "Couldn't read the threshold"
        }
    }
    private var thresholdRead = ThresholdRead.loading
    public private(set) var codexHomes: [CodexHome] = []
    public private(set) var codexRecoveryNeeded = false
    /// A readable message for the last failed change, cleared when the next change starts.
    public var errorMessage: String?
    /// Start at login is registered but waits for the user to allow it in System Settings.
    public private(set) var loginItemNeedsApproval = false

    private let store: SettingsStore
    private let actions: (any ClaudeAccountActions)?
    private let autoSwitch: AutoSwitchHost
    private let coordinator: UsageCoordinator
    private let codexStore: CodexHomeStore
    private let codexSwitcher: CodexSwitcher?
    private let loginItem: any LoginItemControlling
    /// The most recent save; each save waits for the one before it.
    @ObservationIgnored private var lastSave: Task<Void, Never>?
    /// Counts changes. A save reports its failure only if no change came after its own: a later
    /// change's save writes everything again.
    @ObservationIgnored private var changes = 0

    public init(
        store: SettingsStore,
        initial: WaxwaneSettings,
        actions: (any ClaudeAccountActions)?,
        autoSwitch: AutoSwitchHost,
        coordinator: UsageCoordinator,
        codexStore: CodexHomeStore,
        loginItem: any LoginItemControlling,
        codexSwitcher: CodexSwitcher? = nil
    ) {
        self.store = store
        self.settings = initial
        self.actions = actions
        self.autoSwitch = autoSwitch
        self.coordinator = coordinator
        self.codexStore = codexStore
        self.loginItem = loginItem
        self.codexSwitcher = codexSwitcher
    }

    /// For the Settings window opening: shows whether Waxwane really starts at login, then loads the
    /// threshold and the Codex homes.
    public func reload() async {
        reconcileStartAtLogin()
        await readThreshold()
        codexHomes = await codexStore.homes()
        codexRecoveryNeeded = await codexStore.hasPendingSwitch()
    }

    // MARK: Settings

    /// Changes the settings with `change`, then applies what changed: the refresh interval, auto-switch
    /// and Start at login. If the login item can't be changed, Start at login alone goes back to what it
    /// was. Returns the save that follows, which only tests need to wait for.
    @discardableResult
    public func update(_ change: (inout WaxwaneSettings) -> Void) -> Task<Void, Never> {
        changes += 1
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
            loginItemNeedsApproval = loginItem.isAvailable && loginItem.requiresApproval
        }
        return save()
    }

    /// Sets Start at login to whether the login item is registered, which can change outside Waxwane,
    /// as in System Settings. One waiting for approval counts as on, and sets `loginItemNeedsApproval`.
    /// Saved without touching the login item, so it's never registered again from here. A build that
    /// leaves the login item alone (see `LoginItemControlling.isAvailable`) keeps the stored preference.
    public func reconcileStartAtLogin() {
        guard loginItem.isAvailable else { return }
        loginItemNeedsApproval = loginItem.requiresApproval
        let registered = loginItem.isEnabled || loginItemNeedsApproval
        guard registered != settings.startAtLogin else { return }
        changes += 1
        settings.startAtLogin = registered
        save()
    }

    /// Opens Login Items in System Settings, for allowing Waxwane to start at login.
    public func openLoginItemsSettings() {
        loginItem.openSystemSettings()
    }

    /// Returns once every save started so far has finished.
    func waitForPendingSaves() async {
        await lastSave?.value
    }

    /// Saves once the save before it has finished, writing the settings as they are then.
    @discardableResult
    private func save() -> Task<Void, Never> {
        let previous = lastSave
        let change = changes
        let save = Task {
            await previous?.value
            await self.write(for: change)
        }
        lastSave = save
        return save
    }

    /// `ClaudeSwapStatusViewModel` owns the update-check fields, so the store keeps its own values for
    /// them and this copy adopts what was saved. A failure is reported only for the latest `change`.
    private func write(for change: Int) async {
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
            // An earlier change's failure goes unreported: a later change's save writes everything again.
            guard change == changes else { return }
            errorMessage = userMessage(for: error)
        }
    }

    // MARK: Auto-switch threshold

    private enum ThresholdRead {
        case loading, read, claudeSwapMissing, failed
    }

    private func readThreshold() async {
        guard let actions else {
            threshold = nil
            thresholdRead = .claudeSwapMissing
            return
        }
        do {
            threshold = try await actions.autoSwitchThreshold()
            thresholdRead = .read
        } catch WaxwaneError.executableNotFound {
            threshold = nil
            thresholdRead = .claudeSwapMissing
        } catch {
            threshold = nil
            thresholdRead = .failed
        }
    }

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
        thresholdRead = .read
        switch autoSwitch.state {
        case .running, .starting: autoSwitch.restart()
        case .off, .blocked, .stopped: break
        }
    }

    // MARK: Codex accounts

    public func recoverCodexSwitch() async {
        errorMessage = nil
        do {
            guard let codexSwitcher else { return }
            try await codexSwitcher.recover()
            codexHomes = await codexStore.homes()
            codexRecoveryNeeded = await codexStore.hasPendingSwitch()
            await coordinator.refresh(detail: .full, afterChange: true)
        } catch {
            errorMessage = userMessage(for: error)
        }
    }

    /// Drops the recovery data of an interrupted switch, keeping the Codex credentials as they are now.
    public func discardCodexRecovery() async {
        errorMessage = nil
        do {
            guard let codexSwitcher else { return }
            try await codexSwitcher.discardRecovery()
        } catch {
            errorMessage = userMessage(for: error)
        }
        codexHomes = await codexStore.homes()
        codexRecoveryNeeded = await codexStore.hasPendingSwitch()
        await coordinator.refresh(detail: .full, afterChange: true)
    }

    /// A blank name clears the name.
    public func renameCodex(id: String, to name: String, expected: CodexHome? = nil) async {
        errorMessage = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if let codexSwitcher {
                try await codexSwitcher.rename(id: id, to: trimmed.isEmpty ? nil : trimmed, expected: expected)
            } else {
                try await codexStore.rename(id: id, to: trimmed.isEmpty ? nil : trimmed, expected: expected)
            }
        } catch {
            errorMessage = userMessage(for: error)
        }
        codexHomes = await codexStore.homes()
    }

    public func removeCodex(id: String, expected: CodexHome? = nil) async {
        errorMessage = nil
        do {
            if let codexSwitcher {
                try await codexSwitcher.remove(id: id, expected: expected)
            } else {
                try await codexStore.remove(id: id, expected: expected)
            }
        } catch {
            errorMessage = userMessage(for: error)
        }
        codexHomes = await codexStore.homes()
        await coordinator.refresh(detail: .full, afterChange: true)
    }
}
