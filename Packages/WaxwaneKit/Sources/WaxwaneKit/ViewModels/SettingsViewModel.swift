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

    /// Changes a setting that needs no further action than saving.
    public func update(_ change: (inout WaxwaneSettings) -> Void) async {
        errorMessage = nil
        change(&settings)
        await save()
    }

    public func setRefreshInterval(_ interval: RefreshInterval) async {
        await update { $0.refreshInterval = interval }
        coordinator.setInterval(interval)
    }

    public func setAutoSwitchEnabled(_ on: Bool) async {
        await update { $0.autoSwitchEnabled = on }
        autoSwitch.setEnabled(on)
    }

    /// If the login item can't be changed, the setting goes back to what it was.
    public func setStartAtLogin(_ on: Bool) async {
        let previous = settings.startAtLogin
        await update { $0.startAtLogin = on }
        do {
            try loginItem.setEnabled(on)
        } catch {
            settings.startAtLogin = previous
            await save()
            errorMessage = userMessage(for: error)
        }
    }

    private func save() async {
        do {
            try await store.save(settings)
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
