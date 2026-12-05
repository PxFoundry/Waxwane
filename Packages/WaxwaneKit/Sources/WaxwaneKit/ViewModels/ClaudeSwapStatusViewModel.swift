import Foundation
import Observation

/// Why auto-switch is blocked, as set by `ClaudeSwapStatusViewModel`.
public enum AutoSwitchBlockReason {
    /// Until the first check of claude-swap's own menu bar finishes.
    public static let checking = "Checking claude-swap…"
    public static let legacyRunning = "claude-swap menu bar is running"
    /// The check of claude-swap's own menu bar failed, so it may still be running.
    public static let unchecked = "Couldn't check claude-swap's menu bar"
}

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
        // Nothing has checked claude-swap's own menu bar yet; until then it may be auto-switching.
        autoSwitch.setBlocked(AutoSwitchBlockReason.checking)
    }

    /// Detects claude-swap, checks PyPI when a check is due or `force` is set, and reads the legacy
    /// menu bar status. Auto-switch is blocked while claude-swap's own menu bar service is installed, or
    /// when its status couldn't be read.
    public func refresh(force: Bool) async {
        installState = await manager.detect()
        await checkLatestVersion(force: force)

        let status = await manager.legacyMenuBarStatus()
        legacy = status
        switch status {
        case .installed: autoSwitch.setBlocked(AutoSwitchBlockReason.legacyRunning)
        case .unknown: autoSwitch.setBlocked(AutoSwitchBlockReason.unchecked)
        case .notInstalled: autoSwitch.setBlocked(nil)
        }
    }

    /// The daily check (spec §7.4): asks PyPI for the latest version only when a check is due.
    public func checkForUpdatesIfDue() async {
        await checkLatestVersion(force: false)
    }

    /// "Check for updates" in settings: detects the installed version and asks PyPI now, then says
    /// what it found in `lastOutput`.
    public func checkForUpdates() async {
        busy = true
        defer { busy = false }
        installState = await manager.detect()
        if let error = await checkLatestVersion(force: true) {
            lastOutput = "Couldn't check for updates: \(userMessage(for: error))"
        } else if let update = updateAvailable {
            lastOutput = "Update available (\(update))."
        } else if case .installed(let version)? = installState {
            lastOutput = "claude-swap \(version) is up to date."
        } else {
            lastOutput = latestVersion.map { "The latest claude-swap is \($0)." }
        }
    }

    /// "Check again" after installing by hand: forgets earlier lookups, so a claude-swap or uv
    /// installed since is found, then refreshes.
    public func checkAgain() async {
        await manager.invalidateLocations()
        await refresh(force: false)
    }

    /// Installs claude-swap, then refreshes and restarts auto-switch, which stopped with "cswap not
    /// found" if it was on. The restart does nothing while auto-switch is off or blocked.
    ///
    /// The install's output shows in `lastOutput` line by line as it arrives (spec §7.4). Once it
    /// finishes, `lastOutput` is the command's stdout, or the progress if stdout was empty.
    public func install() async {
        busy = true
        defer { busy = false }
        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        let progress = Task { [weak self] in
            var shown: [String] = []
            for await line in lines {
                shown.append(line)
                self?.lastOutput = shown.joined(separator: "\n")
            }
            return shown.joined(separator: "\n")
        }
        let result: Result<String, any Error>
        do {
            result = .success(try await manager.install { continuation.yield($0) })
        } catch {
            result = .failure(error)
        }
        continuation.finish()
        let progressText = await progress.value
        switch result {
        case .success(let output):
            lastOutput = output.isEmpty ? progressText : output
        case .failure(let error):
            lastOutput = userMessage(for: error)
            return
        }
        await refresh(force: false)
        autoSwitch.restart()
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

    /// Asks PyPI for the latest version when `force` is set or a check is due, and records it with the
    /// check time. A failed check keeps the last known version, leaves the check due and returns the error.
    @discardableResult
    private func checkLatestVersion(force: Bool) async -> (any Error)? {
        var persisted = await settingsStore.load()
        var failure: (any Error)?
        if force || UpdateCheckPolicy.isDue(lastCheck: persisted.lastUpdateCheck, now: now()) {
            do {
                let latest = try await manager.latestVersion()
                let checkedAt = now()
                // Only these two fields are written, so a setting changed during the fetch survives.
                persisted = (try? await settingsStore.update {
                    $0.latestClaudeSwapVersion = latest
                    $0.lastUpdateCheck = checkedAt
                }) ?? persisted
            } catch {
                failure = error
            }
        }
        latestVersion = persisted.latestClaudeSwapVersion
        return failure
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
