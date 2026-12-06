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
    /// Why the last "Turn off claude-swap's menu bar" failed, for the handover prompt; nil once it succeeds.
    public private(set) var turnOffError: String?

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
    /// The number of reads started of each kind. A read's result is applied only if no read of its
    /// kind started after it, so overlapping reads can't leave an older result showing.
    @ObservationIgnored private var installReads = 0
    @ObservationIgnored private var versionReads = 0
    @ObservationIgnored private var legacyReads = 0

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
    ///
    /// When refreshes overlap, each result shown comes from the refresh that started last.
    public func refresh(force: Bool) async {
        await detect()
        reportUnsavedCheck(await checkLatestVersion(force: force))
        await readLegacyStatus()
    }

    /// The daily check (spec §7.4): asks PyPI for the latest version only when a check is due.
    public func checkForUpdatesIfDue() async {
        reportUnsavedCheck(await checkLatestVersion(force: false))
    }

    /// "Check for updates" in settings: detects the installed version and asks PyPI now, then says
    /// what it found in `lastOutput`.
    public func checkForUpdates() async {
        busy = true
        defer { busy = false }
        await detect()
        let check = await checkLatestVersion(force: true)
        var output: String?
        if let error = check.fetchError {
            output = "Couldn't check for updates: \(userMessage(for: error))"
        } else if let update = updateAvailable {
            output = "Update available (\(update))."
        } else if case .installed(let version)? = installState {
            output = "claude-swap \(version) is up to date."
        } else {
            output = latestVersion.map { "The latest claude-swap is \($0)." }
        }
        if let saveError = check.saveError {
            output = [output, Self.unsavedCheckText(saveError)].compactMap { $0 }.joined(separator: " ")
        }
        lastOutput = output
    }

    /// "Check again" after installing by hand: forgets earlier lookups, so a claude-swap or uv
    /// installed since is found, then refreshes.
    public func checkAgain() async {
        await manager.invalidateLocations()
        await refresh(force: false)
    }

    /// Installs claude-swap, then refreshes and restarts auto-switch if it stopped, as with "cswap not
    /// found" while it was on. Auto-switch that the refresh unblocked, or that was running, is left alone.
    ///
    /// The install's output shows in `lastOutput` line by line as it arrives (spec §7.4), stderr's
    /// progress and stdout alike, and stays there once it finishes. If it fails, the error replaces it.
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
        let failure: (any Error)?
        do {
            // The lines include stdout's, so the transcript already ends with the command's own output.
            _ = try await manager.install { continuation.yield($0) }
            failure = nil
        } catch {
            failure = error
        }
        continuation.finish()
        lastOutput = await progress.value
        if let failure {
            lastOutput = userMessage(for: failure)
            return
        }
        await refresh(force: false)
        if case .stopped = autoSwitch.state {
            autoSwitch.restart()
        }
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

    private func detect() async {
        installReads += 1
        let read = installReads
        let state = await manager.detect()
        guard read == installReads else { return }
        installState = state
    }

    private func readLegacyStatus() async {
        legacyReads += 1
        let read = legacyReads
        let status = await manager.legacyMenuBarStatus()
        guard read == legacyReads else { return }
        legacy = status
        switch status {
        case .installed: autoSwitch.setBlocked(AutoSwitchBlockReason.legacyRunning)
        case .unknown: autoSwitch.setBlocked(AutoSwitchBlockReason.unchecked)
        case .notInstalled: autoSwitch.setBlocked(nil)
        }
    }

    private struct VersionCheck {
        /// Why PyPI couldn't be asked.
        var fetchError: (any Error)?
        /// Why the version found, and the time of the check, couldn't be saved.
        var saveError: (any Error)?
    }

    /// Asks PyPI for the latest version when `force` is set or a check is due, and records it with the
    /// check time. A failed check keeps the last known version and leaves the check due. A check that
    /// can't be saved still shows the version found, and stays due.
    private func checkLatestVersion(force: Bool) async -> VersionCheck {
        versionReads += 1
        let read = versionReads
        var check = VersionCheck()
        let persisted = await settingsStore.load()
        var latest = persisted.latestClaudeSwapVersion
        if force || UpdateCheckPolicy.isDue(lastCheck: persisted.lastUpdateCheck, now: now()) {
            do {
                let found = try await manager.latestVersion()
                latest = found
                let checkedAt = now()
                do {
                    // Only these two fields are written, so a setting changed during the fetch survives.
                    try await settingsStore.update {
                        $0.latestClaudeSwapVersion = found
                        $0.lastUpdateCheck = checkedAt
                    }
                } catch {
                    check.saveError = error
                }
            } catch {
                check.fetchError = error
            }
        }
        if read == versionReads {
            latestVersion = latest
        }
        return check
    }

    private func reportUnsavedCheck(_ check: VersionCheck) {
        if let saveError = check.saveError {
            lastOutput = Self.unsavedCheckText(saveError)
        }
    }

    private static func unsavedCheckText(_ error: any Error) -> String {
        "Couldn't save the update check: \(userMessage(for: error))"
    }

    /// Uninstalls claude-swap's menu bar service, which frees auto-switch for Waxwane.
    /// A failure shows in `turnOffError` as well as `lastOutput`.
    public func turnOffLegacyMenuBar() async {
        busy = true
        defer { busy = false }
        turnOffError = nil
        do {
            try await manager.uninstallLegacyMenuBar()
        } catch {
            let message = userMessage(for: error)
            lastOutput = message
            turnOffError = message
            return
        }
        await refresh(force: false)
    }
}
