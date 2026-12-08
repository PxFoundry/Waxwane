import AppKit
import Foundation
import Observation
import os
import Synchronization
import WaxwaneKit

/// Builds Waxwane's object graph and runs its startup and shutdown.
@MainActor final class AppEnvironment {
    private static let logger = Logger(subsystem: "app.pxfoundry.waxwane", category: "instance-lock")

    let coordinator: UsageCoordinator
    let autoSwitch: AutoSwitchHost
    let orbit: OrbitViewModel
    let settings: SettingsViewModel
    let addAccount: AddAccountViewModel
    let claudeSwapStatus: ClaudeSwapStatusViewModel
    /// Whether a newer Waxwane is out, from Sparkle.
    var appUpdate: AppUpdateStatus { appUpdater.status }

    private let appUpdater: SparkleUpdater

    private let clock = MinuteClock()
    private let locator: ExecutableLocator
    private let overrides: ExecutableOverrides
    /// Set when this launch is the first; saved by `start()`.
    private let firstLaunchSettings: WaxwaneSettings?
    private let settingsStore: SettingsStore
    private let codexStore: CodexHomeStore
    private var terminationObserver: (any NSObjectProtocol)?
    private var sigtermSource: (any DispatchSourceSignal)?
    /// Held for the life of the process; nil only when the lock file couldn't be used.
    private let instanceLock: InstanceLock?

    init() {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        let root = URL.applicationSupportDirectory.appending(path: "Waxwane", directoryHint: .isDirectory)
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        // Before anything spawns or sweeps: a second Waxwane would be a second auto-switch engine.
        instanceLock = Self.lockSingleInstance(at: root.appending(path: "instance.lock"))

        // Process layer. The locator reads overrides off the main actor, so it gets a thread-safe copy
        // of the settings view model's overrides, kept current by `followExecutableOverrides()`.
        let runner = ProcessRunner()
        let overrides = ExecutableOverrides()
        let locator = ExecutableLocator(
            home: home,
            overrides: { overrides.value },
            fileIsExecutable: { FileManager.default.isExecutableFile(atPath: $0) },
            runner: runner)

        // Settings. A first launch carries over claude-swap's menu bar choices and applies Start at login.
        let settingsStore = SettingsStore(url: root.appending(path: "settings.json"))
        let loginItem = LoginItem()
        var initial = settingsStore.loadSynchronously()
        if !initial.hasCompletedFirstLaunch {
            LegacyCarryOver.apply(
                fileAt: home.appending(path: ".claude-swap-backup/menubar_settings.json"), to: &initial)
            do {
                try loginItem.setEnabled(initial.startAtLogin)
            } catch {
                initial.startAtLogin = false
            }
            initial.hasCompletedFirstLaunch = true
            firstLaunchSettings = initial
        } else {
            firstLaunchSettings = nil
        }
        overrides.value = initial.executableOverrides

        // Claude and Codex.
        let claude = ClaudeSwapCLI(runner: runner, locator: locator)
        let codexStore = CodexHomeStore(root: root)
        let connector: CodexConnector = { codexHome in
            guard let codex = await locator.locate(.codex) else { throw WaxwaneError.executableNotFound("codex") }
            return try await CodexAppServerClient.connect(
                spawner: runner, codex: codex, codexHome: codexHome,
                environment: locator.childEnvironment, clientVersion: WaxwaneKit.version)
        }
        let codexGate = CodexAccessGate()
        let codex = CodexProvider(
            store: codexStore,
            connector: connector,
            rollout: CodexRolloutReader(sessionsDirectory: home.appending(path: ".codex/sessions")), gate: codexGate)
        let codexDaemon = CodexDaemon(runner: runner, locator: locator)
        let codexSwitcher = CodexSwitcher(
            store: codexStore, gate: codexGate, connector: connector, mainDirectory: home.appending(path: ".codex"),
            restartDaemon: { _ = try await codexDaemon.restartIfRunning() },
            otherCodexServers: { CodexServerScanner().otherServers() })
        let enroller = CodexEnroller(store: codexStore, runner: runner, locator: locator, connector: connector, gate: codexGate)

        let coordinator = UsageCoordinator(
            providers: [claude, codex], cache: SnapshotCache(url: root.appending(path: "snapshot.json")))

        // The notifier needs the settings view model, which needs the auto-switch host, which needs the
        // notifier; the reference closes the loop once the view model exists.
        let settingsReference = SettingsReference()
        let notifier = UserNotifier { settingsReference.model?.settings.notificationsEnabled ?? false }
        let autoSwitchPIDFile = AutoSwitchPIDFile(url: root.appending(path: "cswap-auto.pid"))
        let autoSwitch = AutoSwitchHost(
            spawner: runner,
            locator: locator,
            notifier: notifier,
            pidFile: autoSwitchPIDFile,
            // A `cswap auto` left running by a Waxwane that was killed or crashed would be a second engine.
            reapOrphans: { await OrphanedEngineReaper(pidFile: autoSwitchPIDFile).reap() },
            onSwitch: { Task { await coordinator.refresh(detail: .full, afterChange: true) } })

        // Limits claude-swap doesn't report: every Codex account's, and Claude accounts' while its
        // auto-switch engine isn't running.
        let limitStore = LimitAlertStore(url: root.appending(path: "limit-alerts.json"))
        let limitWatcher = LimitWatcher(
            log: limitStore.load(),
            save: limitStore.save,
            notifier: notifier,
            isWatched: { $0.agent == .codex || autoSwitch.state != .running },
            formatter: UsageFormatter(calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent))
        coordinator.onAccountsRead = { agent, accounts in
            Task { await limitWatcher.accountsRead(accounts, of: agent) }
        }

        let claudeSwapStatus = ClaudeSwapStatusViewModel(
            manager: ClaudeSwapManager(
                runner: runner, locator: locator, http: URLSession.shared,
                legacyProbe: SystemLegacyMenuBarProbe(
                    runner: runner, home: home, uid: getuid(), environment: locator.childEnvironment)),
            settingsStore: settingsStore,
            autoSwitch: autoSwitch)
        let settings = SettingsViewModel(
            store: settingsStore,
            initial: initial,
            actions: claude,
            autoSwitch: autoSwitch,
            coordinator: coordinator,
            codexStore: codexStore,
            loginItem: loginItem,
            codexSwitcher: codexSwitcher)
        settingsReference.model = settings

        let appUpdater = SparkleUpdater()
        self.appUpdater = appUpdater
        self.locator = locator
        self.overrides = overrides
        self.settingsStore = settingsStore
        self.codexStore = codexStore
        self.coordinator = coordinator
        self.autoSwitch = autoSwitch
        self.claudeSwapStatus = claudeSwapStatus
        self.settings = settings
        self.orbit = OrbitViewModel(
            coordinator: coordinator,
            actions: claude,
            autoSwitch: autoSwitch,
            settings: { settings.settings },
            updateSettings: { settings.update($0) },
            claudeSwapState: { claudeSwapStatus.installState },
            updateAvailable: { claudeSwapStatus.updateAvailable },
            appUpdateBadge: { appUpdater.status.badgeText },
            codexSwitcher: codexSwitcher,
            onCodexChanged: { await settings.reload() })
        self.addAccount = AddAccountViewModel(actions: claude, enroller: enroller, coordinator: coordinator)

        stopAutoSwitchOnTermination()
        Task { await start() }
        followExecutableOverrides()
    }

    // MARK: Startup

    /// Takes the single-instance lock, or brings the running Waxwane forward and exits.
    ///
    /// A lock file that can't be used is logged, and Waxwane then looks for another running copy
    /// instead (see `InstanceLock.launchDecision`), so it neither runs unguarded nor refuses to run.
    private static func lockSingleInstance(at url: URL) -> InstanceLock? {
        let result = Result { try InstanceLock.acquire(at: url) }
        if case .failure(let error) = result {
            // The error names only the system call and its errno text, never the path or the user.
            logger.error("Couldn't use the single-instance lock: \(String(describing: error), privacy: .public)")
        }
        let bundleID = Bundle.main.bundleIdentifier ?? "app.pxfoundry.waxwane"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        switch InstanceLock.launchDecision(for: result, otherInstances: others.map(\.processIdentifier)) {
        case .proceed:
            return try? result.get().lock
        case .handOver(let pid):
            others.first { $0.processIdentifier == pid }?.activate()
            exit(0)
        }
    }

    /// Shows the cache, starts polling, then checks claude-swap's own menu bar. Any `cswap auto` an
    /// earlier Waxwane left running is stopped before auto-switch is set up, even if it stays off or
    /// blocked; the host's first spawn waits for that too.
    ///
    /// `ClaudeSwapStatusViewModel` blocks auto-switch when it's built, before any UI exists, and only the
    /// check unblocks it, so a second engine never starts. Enabling auto-switch before the check is
    /// therefore safe, and shows "Checking claude-swap…" while it runs.
    ///
    /// Polling doesn't wait for the check: live numbers don't depend on it.
    private func start() async {
        // A sign-in Waxwane quit during leaves an unlisted home behind; nothing else uses it.
        _ = try? await codexStore.sweepUncommittedHomes()
        if let firstLaunchSettings {
            // Field-level, so the update-check fields claude-swap's status writes are kept.
            _ = try? await settingsStore.update { stored in
                stored.autoSwitchEnabled = firstLaunchSettings.autoSwitchEnabled
                stored.refreshInterval = firstLaunchSettings.refreshInterval
                stored.menuBarNumbers = firstLaunchSettings.menuBarNumbers
                stored.startAtLogin = firstLaunchSettings.startAtLogin
                stored.hasCompletedFirstLaunch = true
            }
        }
        // Start at login shows whether Waxwane is registered, which System Settings can change.
        settings.reconcileStartAtLogin()
        await coordinator.loadCached()
        coordinator.start(interval: settings.settings.refreshInterval)
        await autoSwitch.prepareForLaunch()
        autoSwitch.setEnabled(settings.settings.autoSwitchEnabled)
        await claudeSwapStatus.refresh(force: false)
        checkForUpdatesDaily()
    }

    /// Spec §7.4: check PyPI for a newer claude-swap once a day. The launch refresh covers the first
    /// check; this looks hourly and asks PyPI only once a check is due.
    private func checkForUpdatesDaily() {
        let claudeSwapStatus = claudeSwapStatus
        Task {
            while true {
                try? await Task.sleep(for: .seconds(60 * 60))
                await claudeSwapStatus.checkForUpdatesIfDue()
            }
        }
    }

    // MARK: Menu bar

    /// The menu bar label. It sits outside the panel's TimelineView, so the minute tick makes it
    /// redraw for time-derived changes, such as a reading going stale or a reset passing.
    var menuBar: MenuBarPresentation {
        _ = clock.minute
        return orbit.menuBar
    }

    // MARK: Panel

    /// A detailed read, including Codex reset credits, each time the panel opens. The panel calls this
    /// for both of an opening's triggers; the Orbit model refreshes once.
    func panelOpened() {
        Task { await orbit.panelOpened() }
    }

    /// The legacy handover prompt shows while claude-swap's own menu bar is installed, until dismissed.
    var showsLegacyHandover: Bool {
        guard case .installed? = claudeSwapStatus.legacy else { return false }
        return !settings.settings.legacyHandoverDismissed
    }

    func dismissLegacyHandover() {
        settings.update { $0.legacyHandoverDismissed = true }
    }

    // MARK: Executable overrides

    /// Mirrors override changes for the locator, then finds the tools again and refreshes.
    private func followExecutableOverrides() {
        let settings = settings
        Task { [weak self] in
            for await value in Observations({ settings.settings.executableOverrides }) {
                guard let self else { return }
                // The first value is normally the one mirrored at launch.
                guard value != self.overrides.value else { continue }
                self.overrides.value = value
                await self.locator.invalidate()
                await self.claudeSwapStatus.refresh(force: false)
                // A fetch already running uses the old paths.
                await self.coordinator.refresh(detail: .background, afterChange: true)
            }
        }
    }

    // MARK: Shutdown

    /// Runs `AppShutdown` as Waxwane quits, which stops `cswap auto` and any `codex login`.
    /// SIGTERM (for example `kill` or `pkill`) is turned into an ordinary quit so this still runs.
    private func stopAutoSwitchOnTermination() {
        let autoSwitch = autoSwitch
        let coordinator = coordinator
        let addAccount = addAccount
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                AppShutdown.shutDown(
                    coordinator: coordinator, addAccount: addAccount, autoSwitch: autoSwitch, waitingUpTo: 2)
            }
        }

        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { NSApplication.shared.terminate(nil) }
        }
        source.resume()
        sigtermSource = source
    }
}

/// The executable overrides, readable from any thread.
private final class ExecutableOverrides: Sendable {
    private let storage = Mutex<[String: String]>([:])

    var value: [String: String] {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }
}

/// Changes as each minute starts. A TimelineView in the menu bar label redraws it continuously, which
/// keeps the main thread busy, so the label observes this instead.
@MainActor @Observable private final class MinuteClock {
    private(set) var minute = Date.now

    init() {
        Task { [weak self] in
            while true {
                // Worked out afresh each time, so the tick stays on the minute however long each sleep ran.
                try? await Task.sleep(for: .seconds(MinuteBoundary.interval(after: .now)))
                guard let self else { return }
                self.minute = .now
            }
        }
    }
}

/// Lets objects built before the settings view model read it once it exists.
@MainActor private final class SettingsReference {
    weak var model: SettingsViewModel?
}
