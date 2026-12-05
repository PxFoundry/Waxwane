import Foundation
import Observation

/// The state of the separately installed claude-swap tool, and the actions to install, update and
/// hand over from its own menu bar app.
@MainActor @Observable
public final class ClaudeSwapStatusViewModel {
    public private(set) var installState: ClaudeSwapInstallState?
    public private(set) var latestVersion: String?
    public private(set) var legacy: LegacyMenuBarStatus?
    public private(set) var busy = false
    public private(set) var lastOutput: String?

    /// The newest version on PyPI, when claude-swap is installed and older than it.
    public var updateAvailable: String? {
        guard case .installed(let installed) = installState, let latestVersion,
            VersionComparator.isNewer(latestVersion, than: installed)
        else { return nil }
        return latestVersion
    }

    /// What to run to install claude-swap by hand when uv is missing.
    public let uvInstallSteps = ["curl -LsSf https://astral.sh/uv/install.sh | sh", "uv tool install claude-swap"]

    private let manager: ClaudeSwapManager
    private let settingsStore: SettingsStore
    private let autoSwitch: AutoSwitchHost
    private let now: @Sendable () -> Date

    public init(
        manager: ClaudeSwapManager,
        settingsStore: SettingsStore,
        autoSwitch: AutoSwitchHost,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.manager = manager
        self.settingsStore = settingsStore
        self.autoSwitch = autoSwitch
        self.now = now
    }

    /// Detects claude-swap, checks PyPI when a check is due or `force` is set, and reads the legacy
    /// menu bar status. Auto-switch is blocked while claude-swap's own menu bar service is installed.
    public func refresh(force: Bool) async {
        installState = await manager.detect()

        var persisted = await settingsStore.load()
        if force || UpdateCheckPolicy.isDue(lastCheck: persisted.lastUpdateCheck, now: now()) {
            // A failed check keeps the last known version and leaves the check due.
            if let latest = try? await manager.latestVersion() {
                let checkedAt = now()
                // Only these two fields are written, so a setting changed during the fetch survives.
                persisted = (try? await settingsStore.update {
                    $0.latestClaudeSwapVersion = latest
                    $0.lastUpdateCheck = checkedAt
                }) ?? persisted
            }
        }
        latestVersion = persisted.latestClaudeSwapVersion

        let status = await manager.legacyMenuBarStatus()
        legacy = status
        if case .installed = status {
            autoSwitch.setBlocked("claude-swap menu bar is running")
        } else {
            autoSwitch.setBlocked(nil)
        }
    }

    public func install() async {
        busy = true
        defer { busy = false }
        do {
            lastOutput = try await manager.install()
        } catch {
            lastOutput = userMessage(for: error)
            return
        }
        await refresh(force: false)
    }

    public func upgrade() async {
        busy = true
        defer { busy = false }
        do {
            switch try await manager.upgrade() {
            case .upgraded(let from, let to):
                lastOutput = "Updated claude-swap from \(from) to \(to)."
            case .unchanged(let version, let output):
                lastOutput = "Already up to date (\(version)). " + output
            }
        } catch {
            lastOutput = userMessage(for: error)
            return
        }
        await refresh(force: true)
    }

    /// Uninstalls claude-swap's menu bar service, which frees auto-switch for Waxwane.
    public func turnOffLegacyMenuBar() async {
        busy = true
        defer { busy = false }
        do {
            try await manager.uninstallLegacyMenuBar()
        } catch {
            lastOutput = userMessage(for: error)
            return
        }
        await refresh(force: false)
    }
}
