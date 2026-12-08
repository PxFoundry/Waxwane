import Foundation
import Observation
import Synchronization
import Testing
@testable import WaxwaneKit

private final class SecondaryClaudeActions: ClaudeAccountActions {
    private let recorded = Mutex<[String]>([])
    private let failure: WaxwaneError?
    private let threshold: Int
    private let thresholdFailure: WaxwaneError?

    init(failure: WaxwaneError? = nil, threshold: Int = 90, thresholdFailure: WaxwaneError? = nil) {
        self.failure = failure
        self.threshold = threshold
        self.thresholdFailure = thresholdFailure
    }

    var events: [String] { recorded.withLock { $0 } }

    private func record(_ event: String) throws {
        recorded.withLock { $0.append(event) }
        if let failure { throw failure }
    }

    func switchTo(number: Int) async throws {}
    func rotate(_ s: SwitchStrategy) async throws {}
    func addCurrentLogin() async throws { try record("addCurrentLogin") }
    func addSetupToken(_ token: String, email: String?) async throws {
        try record("addSetupToken(\(token), \(email ?? "nil"))")
    }
    func remove(number: Int) async throws {}
    func setAlias(number: Int, alias: String?) async throws {}
    func setDisabled(number: Int, _ disabled: Bool) async throws {}
    func autoSwitchThreshold() async throws -> Int {
        if let thresholdFailure { throw thresholdFailure }
        return threshold
    }
    func setAutoSwitchThreshold(_ pct: Int) async throws { try record("setThreshold(\(pct))") }
}

/// With `approvalOnRegister`, registering leaves the item waiting for approval, as macOS can.
private final class SecondaryLoginItem: LoginItemControlling {
    private struct State {
        var enabled: Bool
        var awaitingApproval: Bool
        var calls: [Bool] = []
        var settingsOpened = 0
    }

    private let state: Mutex<State>
    private let fails: Bool
    private let approvalOnRegister: Bool
    let isAvailable: Bool

    init(
        fails: Bool = false, enabled: Bool = false, available: Bool = true, awaitingApproval: Bool = false,
        approvalOnRegister: Bool = false
    ) {
        self.fails = fails
        self.isAvailable = available
        self.approvalOnRegister = approvalOnRegister
        state = Mutex(State(enabled: enabled, awaitingApproval: awaitingApproval))
    }

    var calls: [Bool] { state.withLock { $0.calls } }
    var settingsOpened: Int { state.withLock { $0.settingsOpened } }
    var isEnabled: Bool { state.withLock { $0.enabled } }
    var requiresApproval: Bool { state.withLock { $0.awaitingApproval } }

    func setEnabled(_ on: Bool) throws {
        state.withLock { $0.calls.append(on) }
        if fails { throw WaxwaneError.commandFailed(command: "login item", message: "denied") }
        let approvalOnRegister = approvalOnRegister
        state.withLock {
            $0.awaitingApproval = on && approvalOnRegister
            $0.enabled = on && !approvalOnRegister
        }
    }

    func openSystemSettings() {
        state.withLock { $0.settingsOpened += 1 }
    }

    /// The user allows the item in System Settings.
    func approve() {
        state.withLock {
            $0.enabled = $0.enabled || $0.awaitingApproval
            $0.awaitingApproval = false
        }
    }
}

/// Fails the next `failuresLeft` writes of a store's saves, as with a full disk.
private final class FailingWrites: Sendable {
    private let state: Mutex<Int>

    init(failuresLeft: Int) { state = Mutex(failuresLeft) }

    var failuresLeft: Int {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    func store(at url: URL) -> SettingsStore {
        SettingsStore(url: url) { [self] data, temp in
            let fails = state.withLock { left -> Bool in
                guard left > 0 else { return false }
                left -= 1
                return true
            }
            if fails { throw WaxwaneError.commandFailed(command: "write", message: "disk full") }
            try data.write(to: temp)
        }
    }
}

private func secondaryAccount(_ agent: Agent, _ id: AccountID, email: String?) -> Account {
    Account(id: id, agent: agent, displayName: email ?? "x", email: email)
}

private let secondaryLegacyOn = LegacyMenuBarStatus.installed(running: true)
private let secondaryLegacyOff = LegacyMenuBarStatus.notInstalled

/// Answers `cswap --version` for the status view model.
private func secondaryVersionRunner() -> FakeRunner {
    FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data("cswap 1.2.0\n".utf8), stderr: Data()) }
}

/// Reads claude-swap's menu bar for the status view model. The first read is held until the test
/// releases it and then reports `first`; later ones report `later`.
private final class GatedLegacyProbe: LegacyMenuBarProbing {
    let legacyReads = Occurrences()
    private let gate = Occurrences()
    private let first: LegacyMenuBarStatus
    private let later: LegacyMenuBarStatus

    init(first: LegacyMenuBarStatus = secondaryLegacyOn, later: LegacyMenuBarStatus = secondaryLegacyOff) {
        self.first = first
        self.later = later
    }

    func releaseFirstLegacyRead() { gate.record() }

    func status() async -> LegacyMenuBarStatus {
        legacyReads.record()
        guard legacyReads.count == 1 else { return later }
        await gate.wait(for: 1)
        return first
    }
}

/// Answers the nth request with `bodies[n]`, once the test has released that request.
private final class SequencedHTTP: HTTPFetching {
    private let bodies: [String]
    private let requests = Mutex(0)
    private let releases: [Occurrences]
    let arrivals = Occurrences()

    init(_ bodies: [String]) {
        self.bodies = bodies
        releases = bodies.map { _ in Occurrences() }
    }

    func data(from url: URL) async throws -> Data {
        let index = requests.withLock { n in
            defer { n += 1 }
            return n
        }
        arrivals.record()
        await releases[index].wait(for: 1)
        return Data(bodies[index].utf8)
    }

    func release(_ index: Int) { releases[index].record() }
}

/// Holds every request until the test calls `release()`.
private final class GatedHTTP: HTTPFetching {
    private let gate = Occurrences()
    let arrivals = Occurrences()
    private let body: Data

    init(_ body: String) { self.body = Data(body.utf8) }

    func data(from url: URL) async throws -> Data {
        arrivals.record()
        await gate.wait(for: 1)
        return body
    }

    func release() { gate.record() }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct SecondaryViewModelTests {
    /// Removes each test's directories when the test ends.
    private let temporary = TemporaryDirectories("waxwane-secondary")

    /// `name` in a new directory of its own.
    private func tempURL(_ name: String) -> URL {
        temporary.path().appending(path: name)
    }

    // MARK: Settings

    private struct SettingsHarness {
        let model: SettingsViewModel
        let store: SettingsStore
        let coordinator: UsageCoordinator
        let autoSwitch: AutoSwitchHost
        let spawner: FakeAutoSpawner
        let sleeper: FakeSleeper
        let actions: SecondaryClaudeActions
        let loginItem: SecondaryLoginItem
        let codexStore: CodexHomeStore
        let provider: FakeUsageProvider
    }

    private func makeSettings(
        actions: Bool = true, loginFails: Bool = false, loginEnabled: Bool? = nil, loginAvailable: Bool = true,
        loginAwaitingApproval: Bool = false, approvalOnRegister: Bool = false,
        threshold: Int = 90, thresholdFailure: WaxwaneError? = nil, initial: WaxwaneSettings = WaxwaneSettings(),
        store: SettingsStore? = nil
    ) -> SettingsHarness {
        let provider = FakeUsageProvider(agent: .claudeCode, results: [.success([])])
        let sleeper = FakeSleeper()
        let coordinator = UsageCoordinator(
            providers: [provider], cache: FakeSnapshotCache(), sleep: { try await sleeper.sleep($0) })
        let spawner = FakeAutoSpawner()
        let autoSwitch = AutoSwitchHost(
            spawner: spawner, locator: FakeLocator(), notifier: RecordingNotifier(),
            sleep: { try await InstantSleeper().sleep($0) }, onSwitch: {})
        let store = store ?? SettingsStore(url: tempURL("settings.json"))
        let claude = SecondaryClaudeActions(threshold: threshold, thresholdFailure: thresholdFailure)
        // Registered as the settings say unless a test says otherwise, so `reload()` has nothing to save.
        let loginItem = SecondaryLoginItem(
            fails: loginFails, enabled: loginEnabled ?? initial.startAtLogin, available: loginAvailable,
            awaitingApproval: loginAwaitingApproval, approvalOnRegister: approvalOnRegister)
        let codexStore = CodexHomeStore(root: tempURL("codex").deletingLastPathComponent(), keychain: FakeCodexKeychain())
        let model = SettingsViewModel(
            store: store, initial: initial, actions: actions ? claude : nil, autoSwitch: autoSwitch,
            coordinator: coordinator, codexStore: codexStore, loginItem: loginItem)
        return SettingsHarness(
            model: model, store: store, coordinator: coordinator, autoSwitch: autoSwitch, spawner: spawner,
            sleeper: sleeper, actions: claude, loginItem: loginItem, codexStore: codexStore, provider: provider)
    }

    @Test func intervalChangeReachesCoordinator() async {
        let h = makeSettings()
        h.coordinator.start(interval: .sixty)
        await h.sleeper.sleeps.wait(for: 1)
        await h.model.update { $0.refreshInterval = .thirty }.value
        await h.sleeper.sleeps.wait(for: 2)
        #expect(h.sleeper.durations == [.seconds(60), .seconds(30)])
        #expect(h.model.settings.refreshInterval == .thirty)
        #expect(await h.store.load().refreshInterval == .thirty)
        h.coordinator.stop()
    }

    @Test func autoSwitchToggleReachesHost() async {
        let h = makeSettings()
        await h.model.update { $0.autoSwitchEnabled = true }.value
        #expect(h.autoSwitch.state == .starting || h.autoSwitch.state == .running)
        #expect(await h.store.load().autoSwitchEnabled)
        await h.model.update { $0.autoSwitchEnabled = false }.value
        #expect(h.autoSwitch.state == .off)
        #expect(await h.store.load().autoSwitchEnabled == false)
    }

    @Test func startAtLoginFailureReverts() async {
        let h = makeSettings(loginFails: true, initial: WaxwaneSettings(startAtLogin: true))
        #expect(h.model.settings.startAtLogin)
        await h.model.update { $0.startAtLogin = false }.value
        #expect(h.loginItem.calls == [false])
        #expect(h.model.settings.startAtLogin)
        #expect(await h.store.load().startAtLogin)
        #expect(h.model.errorMessage == "denied")
    }

    // MARK: Edits that follow each other quickly (each builds on the one before)

    /// Two edits made before the first has saved both stick, in memory at once and then on disk.
    @Test func quickEditsCompose() async {
        let h = makeSettings()
        h.model.update { $0.displayMode = .remaining }
        h.model.update { $0.menuBarMode = .perAgent }
        #expect(h.model.settings.displayMode == .remaining)
        #expect(h.model.settings.menuBarMode == .perAgent)
        await h.model.waitForPendingSaves()
        #expect(h.model.settings.displayMode == .remaining)
        #expect(h.model.settings.menuBarMode == .perAgent)
        let saved = await h.store.load()
        #expect(saved.displayMode == .remaining)
        #expect(saved.menuBarMode == .perAgent)
    }

    /// A double-click on the panel's Display toggle toggles twice, wired as the app wires it.
    @Test func doubleToggleOfTheDisplayModeTogglesTwice() async {
        let h = makeSettings()
        let model = h.model
        let orbit = OrbitViewModel(
            coordinator: h.coordinator, actions: nil, autoSwitch: h.autoSwitch,
            settings: { model.settings }, updateSettings: { model.update($0) },
            claudeSwapState: { nil }, updateAvailable: { nil })
        orbit.toggleDisplayMode()
        #expect(model.settings.displayMode == .remaining)
        orbit.toggleDisplayMode()
        #expect(model.settings.displayMode == .used)
        await model.waitForPendingSaves()
        #expect(await h.store.load().displayMode == .used)
    }

    /// A refused login item change reverts Start at login only, keeping an edit made meanwhile.
    @Test func loginItemRevertKeepsAnEditMadeMeanwhile() async {
        let h = makeSettings(loginFails: true, initial: WaxwaneSettings(startAtLogin: true))
        h.model.update { $0.startAtLogin = false }
        h.model.update { $0.notificationsEnabled = false }
        await h.model.waitForPendingSaves()
        #expect(h.model.settings.startAtLogin)
        #expect(h.model.settings.notificationsEnabled == false)
        let saved = await h.store.load()
        #expect(saved.startAtLogin)
        #expect(saved.notificationsEnabled == false)
    }

    /// Saves run one at a time, so the disk ends up with the last of many quick edits.
    @Test func manyQuickEditsSaveTheLastOne() async {
        let h = makeSettings()
        for interval in [RefreshInterval.thirty, .fiveMinutes, .sixty, .thirty] {
            h.model.update { $0.refreshInterval = interval }
            h.model.update { $0.displayMode = $0.displayMode == .used ? .remaining : .used }
        }
        await h.model.waitForPendingSaves()
        let saved = await h.store.load()
        #expect(saved.refreshInterval == .thirty)
        #expect(saved.displayMode == .used)
        #expect(h.model.settings.refreshInterval == .thirty)
    }

    // MARK: Start at login follows the login item

    /// Opening Settings shows whether Waxwane really starts at login, and saves that.
    @Test func reloadAdoptsTheLoginItemsState() async {
        let h = makeSettings(loginEnabled: false, initial: WaxwaneSettings(startAtLogin: true))
        await h.model.reload()
        #expect(h.model.settings.startAtLogin == false)
        await h.model.waitForPendingSaves()
        #expect(await h.store.load().startAtLogin == false)
        #expect(h.loginItem.calls.isEmpty)

        let on = makeSettings(loginEnabled: true, initial: WaxwaneSettings(startAtLogin: false))
        // Saved off, so the check below can't pass on the default.
        try? await on.store.save(WaxwaneSettings(startAtLogin: false))
        await on.model.reload()
        #expect(on.model.settings.startAtLogin)
        await on.model.waitForPendingSaves()
        #expect(await on.store.load().startAtLogin)
        #expect(on.loginItem.calls.isEmpty)
    }

    /// A build that leaves the login item alone keeps the stored preference.
    @Test func reloadKeepsThePreferenceWhenTheLoginItemIsUnavailable() async {
        let h = makeSettings(loginEnabled: false, loginAvailable: false, initial: WaxwaneSettings(startAtLogin: true))
        await h.model.reload()
        #expect(h.model.settings.startAtLogin)
        #expect(h.loginItem.calls.isEmpty)
    }

    /// A login item waiting for approval stays on, says so, and isn't registered again.
    @Test func loginItemAwaitingApprovalIsShownAndKeptOn() async {
        let h = makeSettings(
            loginEnabled: false, loginAwaitingApproval: true, initial: WaxwaneSettings(startAtLogin: true))
        await h.model.reload()
        #expect(h.model.settings.startAtLogin)
        #expect(h.model.loginItemNeedsApproval)
        #expect(h.loginItem.calls.isEmpty)

        h.model.openLoginItemsSettings()
        #expect(h.loginItem.settingsOpened == 1)
        #expect(h.loginItem.calls.isEmpty)
    }

    /// Approving the item in System Settings clears the prompt at the next reconcile, as when the app
    /// becomes active again.
    @Test func approvalClearsThePromptOnTheNextReconcile() async {
        let h = makeSettings(
            loginEnabled: false, loginAwaitingApproval: true, initial: WaxwaneSettings(startAtLogin: true))
        await h.model.reload()
        #expect(h.model.loginItemNeedsApproval)
        h.loginItem.approve()
        h.model.reconcileStartAtLogin()
        #expect(!h.model.loginItemNeedsApproval)
        #expect(h.model.settings.startAtLogin)
        #expect(h.loginItem.calls.isEmpty)
    }

    /// Turning Start at login on when macOS wants approval says so; turning it off clears that.
    @Test func turningStartAtLoginOnThatNeedsApprovalSaysSo() async {
        let h = makeSettings(approvalOnRegister: true, initial: WaxwaneSettings(startAtLogin: false))
        h.model.update { $0.startAtLogin = true }
        #expect(h.model.settings.startAtLogin)
        #expect(h.model.loginItemNeedsApproval)
        #expect(h.model.errorMessage == nil)

        h.model.update { $0.startAtLogin = false }
        #expect(!h.model.loginItemNeedsApproval)
        #expect(h.loginItem.calls == [true, false])
        await h.model.waitForPendingSaves()
    }

    // MARK: Save failures

    /// A failed save of an earlier edit isn't reported once a later edit has saved everything.
    @Test func failedSaveOfAnEarlierEditIsNotReported() async {
        let writes = FailingWrites(failuresLeft: 1)
        let h = makeSettings(store: writes.store(at: tempURL("settings.json")))
        h.model.update { $0.displayMode = .remaining }
        h.model.update { $0.menuBarMode = .perAgent }
        await h.model.waitForPendingSaves()
        #expect(h.model.errorMessage == nil)
        let saved = await h.store.load()
        #expect(saved.displayMode == .remaining)
        #expect(saved.menuBarMode == .perAgent)
    }

    /// The newest edit's failed save is reported.
    @Test func failedSaveOfTheNewestEditIsReported() async {
        let writes = FailingWrites(failuresLeft: 1)
        let h = makeSettings(store: writes.store(at: tempURL("settings.json")))
        h.model.update { $0.displayMode = .remaining }
        await h.model.waitForPendingSaves()
        #expect(h.model.errorMessage == "disk full")
    }

    @Test func settingsSaveKeepsUpdateCheckFields() async {
        let h = makeSettings()
        let status = ClaudeSwapStatusViewModel(
            manager: ClaudeSwapManager(
                runner: FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data("cswap 1.2.0\n".utf8), stderr: Data()) },
                locator: FakeLocator(), http: FakeHTTP(#"{"info":{"version":"1.3.0"}}"#),
                legacyProbe: FakeLegacyProbe(.unknown)),
            settingsStore: h.store, autoSwitch: h.autoSwitch, now: { Date(timeIntervalSince1970: 1_796_000_000) })
        await status.refresh(force: true)
        await h.model.update { $0.refreshInterval = .thirty }.value
        let saved = await h.store.load()
        #expect(saved.refreshInterval == .thirty)
        #expect(saved.latestClaudeSwapVersion == "1.3.0")
        #expect(saved.lastUpdateCheck == Date(timeIntervalSince1970: 1_796_000_000))
        #expect(h.model.settings.latestClaudeSwapVersion == "1.3.0")
    }

    @Test func settingsChangedDuringUpdateCheckSurvives() async {
        let h = makeSettings()
        let http = GatedHTTP(#"{"info":{"version":"1.4.0"}}"#)
        let status = ClaudeSwapStatusViewModel(
            manager: ClaudeSwapManager(
                runner: FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data("cswap 1.2.0\n".utf8), stderr: Data()) },
                locator: FakeLocator(), http: http, legacyProbe: FakeLegacyProbe(.unknown)),
            settingsStore: h.store, autoSwitch: h.autoSwitch, now: { Date(timeIntervalSince1970: 1_796_000_000) })
        let refresh = Task { await status.refresh(force: true) }
        await http.arrivals.wait(for: 1)
        await h.model.update { $0.refreshInterval = .fiveMinutes }.value
        http.release()
        await refresh.value
        let saved = await h.store.load()
        #expect(saved.refreshInterval == .fiveMinutes)
        #expect(saved.latestClaudeSwapVersion == "1.4.0")
        #expect(saved.lastUpdateCheck == Date(timeIntervalSince1970: 1_796_000_000))
        #expect(status.latestVersion == "1.4.0")
    }

    @Test func wholeSettingsUpdateSavesAndApplies() async {
        let h = makeSettings()
        await h.model.update {
            $0.autoSwitchEnabled = true
            $0.startAtLogin = false
            $0.displayMode = .remaining
        }.value
        let saved = await h.store.load()
        #expect(saved.displayMode == .remaining)
        #expect(saved.autoSwitchEnabled)
        #expect(h.loginItem.calls == [false])
        #expect(h.autoSwitch.state == .starting || h.autoSwitch.state == .running)
    }

    @Test func startAtLoginSuccessSaves() async {
        let h = makeSettings()
        await h.model.update { $0.startAtLogin = false }.value
        #expect(h.model.settings.startAtLogin == false)
        #expect(await h.store.load().startAtLogin == false)
        #expect(h.model.errorMessage == nil)
    }

    @Test func thresholdSetRestartsEngine() async {
        let h = makeSettings(threshold: 90)
        await h.model.reload()
        #expect(h.model.threshold == 90)
        await h.model.update { $0.autoSwitchEnabled = true }.value
        await h.spawner.spawns.wait(for: 1)
        await h.model.setThreshold(95)
        await h.spawner.spawns.wait(for: 2)
        #expect(h.actions.events == ["setThreshold(95)"])
        #expect(h.model.threshold == 95)
    }

    @Test func thresholdDoesNotStartEngineWhenOff() async {
        let h = makeSettings()
        await h.model.setThreshold(80)
        #expect(h.actions.events == ["setThreshold(80)"])
        #expect(h.spawner.spawns.count == 0)
        #expect(h.autoSwitch.state == .off)
    }

    @Test func thresholdOutsideChoicesIsIgnored() async {
        let h = makeSettings()
        await h.model.setThreshold(85)
        #expect(h.actions.events.isEmpty)
        #expect(h.model.threshold == nil)
    }

    @Test func thresholdWithoutClaudeSwapExplains() async {
        let h = makeSettings(actions: false)
        await h.model.reload()
        #expect(h.model.threshold == nil)
        await h.model.setThreshold(90)
        #expect(h.model.errorMessage == "claude-swap isn't set up")
    }

    /// No note while the threshold loads or once it's read; otherwise the note says why there's none.
    @Test func thresholdNoteWhileLoadingAndOnceRead() async {
        let h = makeSettings(threshold: 95)
        #expect(h.model.thresholdNote == nil)
        await h.model.reload()
        #expect(h.model.threshold == 95)
        #expect(h.model.thresholdNote == nil)
    }

    @Test func thresholdNoteWithoutClaudeSwap() async {
        let unset = makeSettings(actions: false)
        await unset.model.reload()
        #expect(unset.model.thresholdNote == "Needs claude-swap")

        let notFound = makeSettings(thresholdFailure: .executableNotFound("cswap"))
        await notFound.model.reload()
        #expect(notFound.model.threshold == nil)
        #expect(notFound.model.thresholdNote == "Needs claude-swap")
    }

    @Test func thresholdNoteWhenTheReadFails() async {
        let h = makeSettings(thresholdFailure: .commandFailed(command: "cswap", message: "boom"))
        await h.model.reload()
        #expect(h.model.threshold == nil)
        #expect(h.model.thresholdNote == "Couldn't read the threshold")
    }

    @Test func codexRenameAndRemove() async throws {
        let h = makeSettings()
        let home = try await h.codexStore.createPendingHome()
        try await h.codexStore.commit(home, displayName: "Old")
        await h.model.reload()
        #expect(h.model.codexHomes.map(\.displayName) == [nil, "Old"])
        await h.model.renameCodex(id: home.id, to: "New")
        #expect(h.model.codexHomes.last?.displayName == "New")
        await h.model.removeCodex(id: home.id)
        #expect(h.model.codexHomes.count == 1)
        #expect(await h.provider.details == [.full])
    }

    // MARK: Add account

    private struct AddHarness {
        let model: AddAccountViewModel
        let actions: SecondaryClaudeActions
        let provider: FakeUsageProvider
        let rpc: FakeCodexRPC
        let runner: FakeRunner
    }

    private func makeAdd(
        actions: Bool = true, failure: WaxwaneError? = nil, loginExit: Int32 = 0, codexEmail: String = "new@example.com",
        existing: [Account] = []
    ) async -> AddHarness {
        let provider = FakeUsageProvider(agent: .codex, results: [.success(existing)])
        let coordinator = UsageCoordinator(providers: [provider], cache: FakeSnapshotCache())
        await coordinator.refresh(detail: .background)
        let claude = SecondaryClaudeActions(failure: failure)
        let rpc = FakeCodexRPC(
            account: #"{"account":{"email":"\#(codexEmail)","planType":"plus","type":"chatgpt","workspaceName":null}}"#)
        let main = FakeCodexRPC(
            account: #"{"account":{"email":"main@example.com","planType":"plus","type":"chatgpt","workspaceName":null}}"#)
        let runner = FakeRunner { _ in ProcessResult(exitCode: loginExit, stdout: Data(), stderr: Data()) }
        let enroller = CodexEnroller(
            store: CodexHomeStore(root: tempURL("codex").deletingLastPathComponent(), keychain: FakeCodexKeychain()),
            runner: runner, locator: FakeLocator(), connector: { home in home == nil ? main : rpc })
        let model = AddAccountViewModel(
            actions: actions ? claude : nil, enroller: enroller, coordinator: coordinator)
        return AddHarness(model: model, actions: claude, provider: provider, rpc: rpc, runner: runner)
    }

    /// Adding an account refetches a provider that was already fetching, however recently that fetch
    /// started: it may predate the new account.
    @Test func addedAccountRefetchesAProviderAlreadyFetching() async {
        let gate = FetchGate()
        let provider = FakeUsageProvider(agent: .claudeCode, results: [.success([])], gate: gate)
        let coordinator = UsageCoordinator(
            providers: [provider], cache: FakeSnapshotCache(), now: { ManualClock().now() })
        let enroller = CodexEnroller(
            store: CodexHomeStore(root: tempURL("codex").deletingLastPathComponent(), keychain: FakeCodexKeychain()),
            runner: FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data(), stderr: Data()) },
            locator: FakeLocator(), connector: { _ in FakeCodexRPC(account: "{}") })
        let model = AddAccountViewModel(actions: SecondaryClaudeActions(), enroller: enroller, coordinator: coordinator)

        // A detailed read in flight, as when the panel has just opened.
        let inFlight = Task { await coordinator.refresh(detail: .full) }
        await gate.arrivals.wait(for: 1)
        await model.addClaudeCurrentLogin()
        gate.open()
        await inFlight.value
        #expect(await provider.details == [.full, .full])
    }

    @Test func tokenValidation() async {
        let h = await makeAdd()
        h.model.tokenText = "sk-ant-short"
        #expect(!h.model.canSubmitToken)
        h.model.tokenText = "  sk-ant-oat01-abcdefghijklmnop  "
        #expect(h.model.canSubmitToken)
        h.model.tokenText = "xx-ant-oat01-abcdefghijklmnopqrstuvwxyz"
        #expect(!h.model.canSubmitToken)
        h.model.tokenText = "sk-ant-" + String(repeating: "a", count: 13)
        #expect(!h.model.canSubmitToken)
        h.model.tokenText = "sk-ant-" + String(repeating: "a", count: 14)
        #expect(h.model.canSubmitToken)
    }

    @Test func addCurrentLoginSucceeds() async {
        let h = await makeAdd()
        await h.model.addClaudeCurrentLogin()
        #expect(h.model.step == .done("Added"))
        #expect(h.actions.events == ["addCurrentLogin"])
        #expect(await h.provider.details == [.background, .full])
    }

    @Test func addCurrentLoginFailureShowsMessage() async {
        let h = await makeAdd(failure: .commandFailed(command: "cswap add", message: "Not logged in"))
        await h.model.addClaudeCurrentLogin()
        #expect(h.model.step == .failed("Not logged in"))
        #expect(await h.provider.details == [.background])
    }

    @Test func claudeAddsWithoutClaudeSwapFail() async {
        let h = await makeAdd(actions: false)
        await h.model.addClaudeCurrentLogin()
        #expect(h.model.step == .failed("claude-swap isn't set up"))
        h.model.tokenText = "sk-ant-oat01-abcdefghijklmnop"
        await h.model.addClaudeToken()
        #expect(h.model.step == .failed("claude-swap isn't set up"))
    }

    @Test func tokenIsTrimmedAndEmailOptional() async {
        let h = await makeAdd()
        h.model.tokenText = "  sk-ant-oat01-abcdefghijklmnop \n"
        h.model.tokenEmail = "   "
        await h.model.addClaudeToken()
        #expect(h.model.tokenText.isEmpty)
        h.model.tokenText = "sk-ant-oat01-abcdefghijklmnop"
        h.model.tokenEmail = " me@example.com "
        await h.model.addClaudeToken()
        #expect(h.actions.events == [
            "addSetupToken(sk-ant-oat01-abcdefghijklmnop, nil)",
            "addSetupToken(sk-ant-oat01-abcdefghijklmnop, me@example.com)",
        ])
        #expect(h.model.step == .done("Added"))
    }

    @Test func codexSignInSucceeds() async {
        let h = await makeAdd()
        h.model.codexName = "  Work "
        await h.model.signInCodex()
        #expect(h.model.step == .done("Added Work"))
        #expect(await h.provider.details == [.background, .full])
    }

    @Test func codexBlankNameDefaults() async {
        let h = await makeAdd()
        h.model.codexName = "   "
        await h.model.signInCodex()
        // No name: the spec §8.4 default, the email name here, not a made-up "Codex account".
        #expect(h.model.step == .done("Added new"))
    }

    @Test func codexDuplicateMessage() async {
        let existing = [secondaryAccount(.codex, .codexMain, email: "New@Example.com")]
        let h = await makeAdd(existing: existing)
        await h.model.signInCodex()
        #expect(h.model.step == .failed(
            "That account is already in Waxwane (new@example.com). Each Codex account can only live in one place, or one of them gets signed out."))
    }

    @Test func resetReturnsToChooseAgentAndClearsFields() async {
        let h = await makeAdd()
        h.model.tokenText = "sk-ant-oat01-abcdefghijklmnop"
        h.model.tokenEmail = "me@example.com"
        h.model.codexName = "Work"
        h.model.step = .failed("Sign-in was cancelled.")
        h.model.reset()
        #expect(h.model.step == .chooseAgent)
        #expect(h.model.tokenText.isEmpty)
        #expect(h.model.tokenEmail.isEmpty)
        #expect(h.model.codexName.isEmpty)
    }

    /// The empty panel's "Add Claude account" and "Add Codex account" open Add Account at that agent's
    /// first step, with empty fields.
    @Test func resetForAnAgentStartsAtItsFirstStep() async {
        let h = await makeAdd()
        h.model.codexName = "Work"
        h.model.tokenText = "sk-ant-oat01-abcdefghijklmnop"
        h.model.reset(adding: .claudeCode)
        #expect(h.model.step == .claudeInstructions)
        #expect(h.model.codexName.isEmpty)
        #expect(h.model.tokenText.isEmpty)
        h.model.codexName = "Work"
        h.model.reset(adding: .codex)
        #expect(h.model.step == .codexSignIn)
        #expect(h.model.codexName.isEmpty)
        h.model.reset(adding: nil)
        #expect(h.model.step == .chooseAgent)
    }

    @Test func resetForAnAgentLeavesAnActionInProgressAlone() async {
        let h = await makeAdd()
        h.model.step = .working("Waiting for browser sign-in…")
        h.model.reset(adding: .claudeCode)
        #expect(h.model.step == .working("Waiting for browser sign-in…"))
    }

    @Test func resetLeavesAnActionInProgressAlone() async {
        let h = await makeAdd()
        h.model.codexName = "Work"
        h.model.step = .working("Waiting for browser sign-in…")
        h.model.reset()
        #expect(h.model.step == .working("Waiting for browser sign-in…"))
        #expect(h.model.codexName == "Work")
    }

    /// A `codex login` that runs until its task is cancelled, then throws like `ProcessRunner`.
    /// After 20 seconds it gives up with `.timeout`, so a cancel that never arrives fails the test
    /// instead of hanging it.
    private final class HangingLoginRunner: ProcessRunning {
        let arrivals = Occurrences()
        func run(_ command: Command) async throws -> ProcessResult {
            arrivals.record()
            try? await Task.sleep(for: .seconds(20))
            try Task.checkCancellation()
            throw WaxwaneError.timeout
        }
    }

    @Test func codexSignInCanBeCancelled() async throws {
        let root = tempURL("codex").deletingLastPathComponent()
        let provider = FakeUsageProvider(agent: .codex, results: [.success([])])
        let coordinator = UsageCoordinator(providers: [provider], cache: FakeSnapshotCache())
        let runner = HangingLoginRunner()
        let enroller = CodexEnroller(
            store: CodexHomeStore(root: root, keychain: FakeCodexKeychain()), runner: runner, locator: FakeLocator(),
            connector: { _ in FakeCodexRPC() })
        let model = AddAccountViewModel(actions: nil, enroller: enroller, coordinator: coordinator)
        #expect(!model.canCancelSignIn)

        let signIn = Task { await model.signInCodex() }
        await runner.arrivals.wait(for: 1)
        #expect(model.step == .working("Waiting for browser sign-in…"))
        #expect(model.canCancelSignIn)

        model.cancelSignIn()
        await signIn.value
        #expect(model.step == .failed("Sign-in was cancelled."))
        #expect(!model.canCancelSignIn)
        let homes = root.appending(path: "codex-homes").path(percentEncoded: false)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: homes)) ?? []).isEmpty)
        #expect(await provider.details.isEmpty)
    }

    @Test func cancelWithoutSignInDoesNothing() async {
        let h = await makeAdd()
        h.model.step = .codexSignIn
        h.model.cancelSignIn()
        #expect(h.model.step == .codexSignIn)
    }

    @Test func codexCancelledMessage() async {
        let h = await makeAdd(loginExit: 1)
        await h.model.signInCodex()
        #expect(h.model.step == .failed("Sign-in was cancelled."))
        #expect(await h.provider.details == [.background])
    }

    // MARK: claude-swap status

    private struct StatusHarness {
        let model: ClaudeSwapStatusViewModel
        let store: SettingsStore
        let autoSwitch: AutoSwitchHost
        let runner: FakeRunner
        let http: FakeHTTP
        let clock: ManualClock
    }

    private final class Script: Sendable {
        let legacy: Mutex<LegacyMenuBarStatus>
        let version: Mutex<String>
        /// Makes reading claude-swap's menu bar fail.
        let legacyFails = Mutex(false)
        /// Makes `cswap menubar --uninstall-service` fail.
        let uninstallFails = Mutex(false)
        init(legacy: LegacyMenuBarStatus, version: String) {
            self.legacy = Mutex(legacy)
            self.version = Mutex(version)
        }
    }

    private func makeStatus(
        installed: String = "1.2.0", latest: String = "1.3.0", legacy: LegacyMenuBarStatus = secondaryLegacyOff,
        locator: FakeLocator = FakeLocator(), uvInstallExit: Int32 = 0, httpBody: String? = nil,
        httpGate: FetchGate? = nil,
        settings: WaxwaneSettings = WaxwaneSettings(), settingsStore: SettingsStore? = nil
    ) async -> (StatusHarness, Script) {
        let script = Script(legacy: legacy, version: installed)
        let runner = FakeRunner { command in
            let ok = { (out: String) in ProcessResult(exitCode: 0, stdout: Data(out.utf8), stderr: Data()) }
            switch command.arguments.first {
            case "--version": return ok("cswap \(script.version.withLock { $0 })\n")
            case "menubar":
                if command.arguments.contains("--uninstall-service") {
                    if script.uninstallFails.withLock({ $0 }) {
                        return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("permission denied".utf8))
                    }
                    script.legacy.withLock { $0 = secondaryLegacyOff }
                    return ok("")
                }
                return ok("")
            case "upgrade": return ok("Already up to date\n")
            case "tool": return ProcessResult(exitCode: uvInstallExit, stdout: Data("installed\n".utf8), stderr: Data("boom".utf8))
            default: return ok("")
            }
        }
        let http = FakeHTTP(httpBody ?? #"{"info":{"version":"\#(latest)"}}"#, gate: httpGate)
        let probe = FakeLegacyProbe { script.legacyFails.withLock { $0 } ? .unknown : script.legacy.withLock { $0 } }
        let manager = ClaudeSwapManager(runner: runner, locator: locator, http: http, legacyProbe: probe)
        let store = settingsStore ?? SettingsStore(url: tempURL("settings.json"))
        try? await store.save(settings)
        let spawner = FakeAutoSpawner()
        let autoSwitch = AutoSwitchHost(
            spawner: spawner, locator: FakeLocator(), notifier: RecordingNotifier(),
            sleep: { try await InstantSleeper().sleep($0) }, onSwitch: {})
        let clock = ManualClock()
        let model = ClaudeSwapStatusViewModel(
            manager: manager, settingsStore: store, autoSwitch: autoSwitch, now: { clock.now() })
        return (StatusHarness(model: model, store: store, autoSwitch: autoSwitch, runner: runner, http: http, clock: clock), script)
    }

    @Test func updateAvailableWhenNewer() async {
        let (h, _) = await makeStatus(installed: "1.2.0", latest: "1.3.0")
        await h.model.refresh(force: false)
        #expect(h.model.installState == .installed(version: "1.2.0"))
        #expect(h.model.latestVersion == "1.3.0")
        #expect(h.model.updateAvailable == "1.3.0")
        let saved = await h.store.load()
        #expect(saved.latestClaudeSwapVersion == "1.3.0")
        #expect(saved.lastUpdateCheck == h.clock.now())
    }

    @Test func noUpdateWhenEqual() async {
        let (h, _) = await makeStatus(installed: "1.3.0", latest: "1.3.0")
        await h.model.refresh(force: false)
        #expect(h.model.latestVersion == "1.3.0")
        #expect(h.model.updateAvailable == nil)
    }

    @Test func noUpdateCheckingWhenNotDue() async {
        let settings = WaxwaneSettings(
            lastUpdateCheck: ManualClock().now(), latestClaudeSwapVersion: "1.2.5")
        let (h, _) = await makeStatus(installed: "1.2.0", latest: "9.9.9", settings: settings)
        await h.model.refresh(force: false)
        #expect(h.http.urls.isEmpty)
        #expect(h.model.latestVersion == "1.2.5")
        #expect(h.model.updateAvailable == "1.2.5")
        await h.model.refresh(force: true)
        #expect(h.http.urls.count == 1)
        #expect(h.model.latestVersion == "9.9.9")
    }

    @Test func failedPyPICheckKeepsPersistedVersion() async {
        let settings = WaxwaneSettings(latestClaudeSwapVersion: "1.2.5")
        let (h, _) = await makeStatus(httpBody: "not json", settings: settings)
        await h.model.refresh(force: false)
        #expect(h.model.latestVersion == "1.2.5")
        #expect(await h.store.load().lastUpdateCheck == nil)
    }

    @Test func updateAvailableOnlyWhenInstalled() async {
        let settings = WaxwaneSettings(latestClaudeSwapVersion: "1.3.0")
        let (h, _) = await makeStatus(
            locator: FakeLocator(missing: [.cswap]), settings: settings)
        await h.model.refresh(force: false)
        #expect(h.model.installState == .missing(uvAvailable: true))
        #expect(h.model.updateAvailable == nil)
    }

    @Test func legacyInstalledBlocksAutoSwitch() async {
        let (h, _) = await makeStatus(legacy: secondaryLegacyOn)
        h.autoSwitch.setEnabled(true)
        await h.model.refresh(force: false)
        #expect(h.model.legacy == .installed(running: true))
        #expect(h.autoSwitch.state == .blocked(reason: "claude-swap menu bar is running"))
    }

    /// Auto-switch stays blocked from launch until claude-swap's menu bar has been checked, so turning
    /// it on during the check can't start a second engine.
    @Test func autoSwitchBlockedUntilFirstCheck() async {
        let (h, _) = await makeStatus(legacy: secondaryLegacyOff)
        h.autoSwitch.setEnabled(true)
        #expect(h.autoSwitch.state == .blocked(reason: AutoSwitchBlockReason.checking))
        await h.model.refresh(force: false)
        #expect(h.autoSwitch.state != .blocked(reason: AutoSwitchBlockReason.checking))
        #expect(h.autoSwitch.state != .off)
    }

    @Test func failedLegacyCheckKeepsAutoSwitchBlocked() async {
        let (h, script) = await makeStatus(legacy: secondaryLegacyOn)
        script.legacyFails.withLock { $0 = true }
        h.autoSwitch.setEnabled(true)
        await h.model.refresh(force: false)
        #expect(h.model.legacy == .unknown)
        #expect(h.autoSwitch.state == .blocked(reason: AutoSwitchBlockReason.unchecked))
    }

    @Test func failedLegacyCheckBlocksARunningEngine() async {
        let (h, script) = await makeStatus(legacy: secondaryLegacyOff)
        h.autoSwitch.setEnabled(true)
        await h.model.refresh(force: false)
        #expect(h.autoSwitch.state != .off)
        #expect(!isBlocked(h.autoSwitch.state))
        script.legacyFails.withLock { $0 = true }
        await h.model.refresh(force: false)
        #expect(h.autoSwitch.state == .blocked(reason: AutoSwitchBlockReason.unchecked))
    }

    private func isBlocked(_ state: AutoSwitchHost.State) -> Bool {
        if case .blocked = state { return true }
        return false
    }

    @Test func installedButStoppedLegacyAlsoBlocks() async {
        let (h, _) = await makeStatus(legacy: .installed(running: false))
        h.autoSwitch.setEnabled(true)
        await h.model.refresh(force: false)
        #expect(h.autoSwitch.state == .blocked(reason: "claude-swap menu bar is running"))
    }

    @Test func turnOffLegacyUnblocks() async {
        let (h, _) = await makeStatus(legacy: secondaryLegacyOn)
        h.autoSwitch.setEnabled(true)
        await h.model.refresh(force: false)
        #expect(h.autoSwitch.state == .blocked(reason: "claude-swap menu bar is running"))
        await h.model.turnOffLegacyMenuBar()
        #expect(h.model.legacy == .notInstalled)
        #expect(h.autoSwitch.state != .off)
        #expect(!h.model.busy)
        #expect(h.runner.commands.contains { $0.arguments == ["menubar", "--uninstall-service"] })
    }

    /// "Turn off" failing is reported for the handover prompt, and cleared by the next attempt.
    @Test func failedTurnOffIsReportedForThePrompt() async {
        let (h, script) = await makeStatus(legacy: secondaryLegacyOn)
        h.autoSwitch.setEnabled(true)
        await h.model.refresh(force: false)
        script.uninstallFails.withLock { $0 = true }
        await h.model.turnOffLegacyMenuBar()
        #expect(h.model.turnOffError?.contains("permission denied") == true)
        #expect(h.autoSwitch.state == .blocked(reason: AutoSwitchBlockReason.legacyRunning))

        script.uninstallFails.withLock { $0 = false }
        await h.model.turnOffLegacyMenuBar()
        #expect(h.model.turnOffError == nil)
        #expect(h.model.legacy == .notInstalled)
    }

    /// A version check that can't be saved still shows the version found, and warns until a check
    /// is saved. The warning has its own field, so it never replaces other output.
    @Test func unsavableUpdateCheckWarnsUntilACheckIsSaved() async throws {
        let writes = FailingWrites(failuresLeft: .max)
        let (h, _) = await makeStatus(
            installed: "1.2.0", latest: "1.3.0", settingsStore: writes.store(at: tempURL("settings.json")))
        await h.model.refresh(force: false)
        #expect(h.model.latestVersion == "1.3.0")
        #expect(h.model.updateCheckWarning?.hasPrefix("Couldn't save the update check: ") == true)
        #expect(h.model.lastOutput == nil)

        await h.model.checkForUpdates()
        #expect(h.model.lastOutput == "cswap Update Available (1.3.0).")
        #expect(h.model.updateCheckWarning != nil)

        writes.failuresLeft = 0
        await h.model.checkForUpdates()
        #expect(h.model.updateCheckWarning == nil)
        #expect(await h.store.load().latestClaudeSwapVersion == "1.3.0")
    }

    /// "Check for updates" reports the version its own fetch found, even when a later check's fetch
    /// started first and so decides what `latestVersion` shows.
    @Test func checkForUpdatesReportsTheVersionItsFetchFound() async {
        let http = SequencedHTTP([#"{"info":{"version":"1.3.0"}}"#, #"{"info":{"version":"1.3.0"}}"#])
        let store = SettingsStore(url: tempURL("settings.json"))
        try? await store.save(WaxwaneSettings(lastUpdateCheck: ManualClock().now(), latestClaudeSwapVersion: "1.2.0"))
        let model = ClaudeSwapStatusViewModel(
            manager: ClaudeSwapManager(
                runner: FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data("cswap 1.2.0\n".utf8), stderr: Data()) },
                locator: FakeLocator(), http: http, legacyProbe: FakeLegacyProbe(.unknown)),
            settingsStore: store,
            autoSwitch: AutoSwitchHost(
                spawner: FakeAutoSpawner(), locator: FakeLocator(), notifier: RecordingNotifier(), onSwitch: {}),
            now: { ManualClock().now() })

        let first = Task { await model.checkForUpdates() }
        await http.arrivals.wait(for: 1)
        let second = Task { await model.checkForUpdates() }
        await http.arrivals.wait(for: 2)
        // The first fetch finishes while the second, newer one is still out.
        http.release(0)
        await first.value
        #expect(model.lastOutput == "cswap Update Available (1.3.0).")

        http.release(1)
        await second.value
        #expect(model.lastOutput == "cswap Update Available (1.3.0).")
        #expect(model.latestVersion == "1.3.0")
    }

    /// An install's transcript stays in `lastOutput` when the refresh after it can't save its check.
    @Test func unsavableCheckAfterInstallKeepsTheTranscript() async {
        let writes = FailingWrites(failuresLeft: .max)
        let (h, _) = await makeStatus(settingsStore: writes.store(at: tempURL("settings.json")))
        await h.model.install()
        #expect(h.model.lastOutput == "installed\nboom")
        #expect(h.model.updateCheckWarning != nil)
    }

    /// A check that only reads the saved version, finishing while a forced check is still asking PyPI,
    /// doesn't replace what the forced check finds.
    @Test func savedVersionReadDoesNotOverrideAForcedCheck() async {
        let http = GatedHTTP(#"{"info":{"version":"1.3.0"}}"#)
        let store = SettingsStore(url: tempURL("settings.json"))
        try? await store.save(WaxwaneSettings(lastUpdateCheck: ManualClock().now(), latestClaudeSwapVersion: "1.2.0"))
        let model = ClaudeSwapStatusViewModel(
            manager: ClaudeSwapManager(
                runner: FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data("cswap 1.2.0\n".utf8), stderr: Data()) },
                locator: FakeLocator(), http: http, legacyProbe: FakeLegacyProbe(.unknown)),
            settingsStore: store,
            autoSwitch: AutoSwitchHost(
                spawner: FakeAutoSpawner(), locator: FakeLocator(), notifier: RecordingNotifier(), onSwitch: {}),
            now: { ManualClock().now() })

        let check = Task { await model.checkForUpdates() }
        await http.arrivals.wait(for: 1)
        // Not due, so this reads the saved 1.2.0.
        await model.checkForUpdatesIfDue()
        http.release()
        await check.value

        #expect(model.latestVersion == "1.3.0")
        #expect(model.lastOutput == "cswap Update Available (1.3.0).")
    }

    /// When two refreshes overlap, the one started last decides, whichever finishes last.
    @Test func overlappingRefreshesKeepTheNewestResult() async {
        let probe = GatedLegacyProbe()
        let runner = secondaryVersionRunner()
        let store = SettingsStore(url: tempURL("settings.json"))
        try? await store.save(WaxwaneSettings(lastUpdateCheck: ManualClock().now()))
        let autoSwitch = AutoSwitchHost(
            spawner: FakeAutoSpawner(), locator: FakeLocator(), notifier: RecordingNotifier(),
            sleep: { try await InstantSleeper().sleep($0) }, onSwitch: {})
        let model = ClaudeSwapStatusViewModel(
            manager: ClaudeSwapManager(runner: runner, locator: FakeLocator(), http: FakeHTTP("{}"), legacyProbe: probe),
            settingsStore: store, autoSwitch: autoSwitch, now: { ManualClock().now() })
        autoSwitch.setEnabled(true)

        // The first refresh reads claude-swap's menu bar as installed, but only after the second has
        // read it as turned off.
        let first = Task { await model.refresh(force: false) }
        await probe.legacyReads.wait(for: 1)
        await model.refresh(force: false)
        #expect(model.legacy == .notInstalled)
        probe.releaseFirstLegacyRead()
        await first.value

        #expect(model.legacy == .notInstalled)
        #expect(!isBlocked(autoSwitch.state))
        autoSwitch.setEnabled(false)
    }

    /// The mirror case: a stale "not installed" can't unblock auto-switch after a newer "installed".
    @Test func staleNotInstalledDoesNotUnblockAfterANewerInstalled() async {
        let probe = GatedLegacyProbe(first: secondaryLegacyOff, later: secondaryLegacyOn)
        let runner = secondaryVersionRunner()
        let store = SettingsStore(url: tempURL("settings.json"))
        try? await store.save(WaxwaneSettings(lastUpdateCheck: ManualClock().now()))
        let spawner = FakeAutoSpawner()
        let autoSwitch = AutoSwitchHost(
            spawner: spawner, locator: FakeLocator(), notifier: RecordingNotifier(),
            sleep: { try await InstantSleeper().sleep($0) }, onSwitch: {})
        let model = ClaudeSwapStatusViewModel(
            manager: ClaudeSwapManager(runner: runner, locator: FakeLocator(), http: FakeHTTP("{}"), legacyProbe: probe),
            settingsStore: store, autoSwitch: autoSwitch, now: { ManualClock().now() })
        autoSwitch.setEnabled(true)

        let first = Task { await model.refresh(force: false) }
        await probe.legacyReads.wait(for: 1)
        await model.refresh(force: false)
        #expect(model.legacy == .installed(running: true))
        probe.releaseFirstLegacyRead()
        await first.value

        #expect(model.legacy == .installed(running: true))
        #expect(autoSwitch.state == .blocked(reason: AutoSwitchBlockReason.legacyRunning))
        #expect(spawner.commands.isEmpty)
    }

    /// A hung PyPI fetch at launch doesn't keep auto-switch at "Checking claude-swap…": the legacy
    /// menu bar check, which alone decides the block, doesn't wait for it.
    @Test func legacyStatusDoesNotWaitForTheUpdateCheck() async {
        let gate = FetchGate()
        let (h, _) = await makeStatus(httpGate: gate)
        h.autoSwitch.setEnabled(true)
        #expect(h.autoSwitch.state == .blocked(reason: AutoSwitchBlockReason.checking))

        let refresh = Task { await h.model.refresh(force: false) }
        await gate.arrivals.wait(for: 1)
        for await state in Observations({ h.autoSwitch.state }) where state != .blocked(reason: AutoSwitchBlockReason.checking) {
            break
        }
        #expect(h.model.legacy == .notInstalled)
        #expect(h.model.latestVersion == nil)

        gate.open()
        await refresh.value
        #expect(h.model.latestVersion == "1.3.0")
        h.autoSwitch.setEnabled(false)
    }

    @Test func upgradeUnchangedExplains() async {
        let (h, _) = await makeStatus(installed: "1.2.0")
        await h.model.upgrade()
        #expect(h.model.lastOutput == "Already up to date (1.2.0). Already up to date\n")
        #expect(!h.model.busy)
        #expect(h.http.urls.count == 1)
    }

    @Test func installStoresOutputAndRefreshes() async {
        let (h, _) = await makeStatus()
        await h.model.install()
        // Every line of output, stdout's "installed" then stderr's "boom", as the runner reported them.
        #expect(h.model.lastOutput == "installed\nboom")
        #expect(h.model.installState == .installed(version: "1.2.0"))
        #expect(!h.model.busy)
    }

    @Test func installFailureShowsMessage() async {
        let (h, _) = await makeStatus(locator: FakeLocator(missing: [.uv]))
        await h.model.install()
        #expect(h.model.lastOutput == "uv wasn't found")
        #expect(!h.model.busy)
    }

    // MARK: Update checks (spec §7.4: daily, and on demand from settings)

    @Test func checkForUpdatesFetchesEvenWhenNotDue() async {
        let settings = WaxwaneSettings(lastUpdateCheck: ManualClock().now(), latestClaudeSwapVersion: "1.2.0")
        let (h, _) = await makeStatus(installed: "1.2.0", latest: "1.3.0", settings: settings)
        await h.model.checkForUpdates()
        #expect(h.http.urls.count == 1)
        #expect(h.model.installState == .installed(version: "1.2.0"))
        #expect(h.model.updateAvailable == "1.3.0")
        #expect(h.model.lastOutput == "cswap Update Available (1.3.0).")
        #expect(await h.store.load().lastUpdateCheck == h.clock.now())
        #expect(!h.model.busy)
    }

    @Test func checkForUpdatesSaysWhenUpToDate() async {
        let (h, _) = await makeStatus(installed: "1.3.0", latest: "1.3.0")
        await h.model.checkForUpdates()
        #expect(h.model.lastOutput == "claude-swap 1.3.0 is up to date.")
    }

    @Test func checkForUpdatesReportsAFailedCheck() async {
        let settings = WaxwaneSettings(latestClaudeSwapVersion: "1.2.5")
        let (h, _) = await makeStatus(httpBody: "not json", settings: settings)
        await h.model.checkForUpdates()
        #expect(h.model.lastOutput?.hasPrefix("Couldn't check for updates: ") == true)
        #expect(h.model.latestVersion == "1.2.5")
    }

    @Test func dailyCheckRunsOnlyWhenDue() async {
        let settings = WaxwaneSettings(lastUpdateCheck: ManualClock().now(), latestClaudeSwapVersion: "1.2.0")
        let (h, _) = await makeStatus(installed: "1.2.0", latest: "1.3.0", settings: settings)
        await h.model.checkForUpdatesIfDue()
        #expect(h.http.urls.isEmpty)

        h.clock.advance(by: UpdateCheckPolicy.interval)
        await h.model.checkForUpdatesIfDue()
        #expect(h.http.urls.count == 1)
        #expect(h.model.latestVersion == "1.3.0")
        #expect(await h.store.load().lastUpdateCheck == h.clock.now())
        // The daily check only asks PyPI; it doesn't run cswap.
        #expect(h.runner.commands.isEmpty)
    }

    // MARK: Check again and install

    /// Records invalidations; cswap is found once `installed` is set.
    private final class SwitchableLocator: ExecutableLocating {
        private let state = Mutex((installed: false, invalidations: 0))
        let childEnvironment: [String: String] = ["PATH": "/fake/bin", "HOME": "/fake"]

        var invalidations: Int { state.withLock { $0.invalidations } }
        func install() { state.withLock { $0.installed = true } }

        func locate(_ tool: Tool) async -> URL? {
            tool != .cswap || state.withLock({ $0.installed }) ? URL(filePath: "/fake/\(tool.rawValue)") : nil
        }

        func invalidate() async { state.withLock { $0.invalidations += 1 } }
    }

    private func makeSwitchable() async -> (ClaudeSwapStatusViewModel, AutoSwitchHost, SwitchableLocator, FakeAutoSpawner) {
        let locator = SwitchableLocator()
        let runner = FakeRunner { command in
            let ok = { (out: String) in ProcessResult(exitCode: 0, stdout: Data(out.utf8), stderr: Data()) }
            switch command.arguments.first {
            case "tool":
                locator.install()
                return ok("installed\n")
            case "--version": return ok("cswap 1.2.0\n")
            default: return ok("")
            }
        }
        let store = SettingsStore(url: tempURL("settings.json"))
        try? await store.save(WaxwaneSettings(lastUpdateCheck: ManualClock().now()))
        let spawner = FakeAutoSpawner()
        let autoSwitch = AutoSwitchHost(
            spawner: spawner, locator: locator, notifier: RecordingNotifier(),
            sleep: { try await InstantSleeper().sleep($0) }, onSwitch: {})
        let model = ClaudeSwapStatusViewModel(
            manager: ClaudeSwapManager(runner: runner, locator: locator, http: FakeHTTP("{}"), legacyProbe: FakeLegacyProbe()),
            settingsStore: store, autoSwitch: autoSwitch, now: { ManualClock().now() })
        return (model, autoSwitch, locator, spawner)
    }

    /// "Check again" finds a claude-swap installed from Terminal, so it forgets earlier misses first.
    @Test func checkAgainForgetsCachedLocations() async {
        let (model, _, locator, _) = await makeSwitchable()
        await model.refresh(force: false)
        #expect(model.installState == .missing(uvAvailable: true))
        let before = locator.invalidations
        locator.install()
        await model.checkAgain()
        #expect(locator.invalidations == before + 1)
        #expect(model.installState == .installed(version: "1.2.0"))
    }

    /// Auto-switch stopped with "cswap not found" starts once claude-swap is installed.
    @Test func installRestartsStoppedAutoSwitch() async {
        let (model, autoSwitch, _, _) = await makeSwitchable()
        autoSwitch.setEnabled(true)
        await model.refresh(force: false)
        for await state in Observations({ autoSwitch.state }) where state == .stopped(reason: "cswap not found") {
            break
        }
        await model.install()
        #expect(model.installState == .installed(version: "1.2.0"))
        #expect(autoSwitch.state == .starting || autoSwitch.state == .running)
    }

    /// Installing again while auto-switch runs leaves the running engine alone.
    @Test func installLeavesRunningAutoSwitchAlone() async {
        let (model, autoSwitch, locator, spawner) = await makeSwitchable()
        locator.install()
        autoSwitch.setEnabled(true)
        await model.refresh(force: false)
        await spawner.spawns.wait(for: 1)
        await model.install()
        #expect(model.installState == .installed(version: "1.2.0"))
        #expect(!spawner.processes[0].terminated)
        #expect(spawner.commands.count == 1)
        autoSwitch.setEnabled(false)
    }

    /// A status model whose `cswap upgrade` moves claude-swap from 1.2.0 to `upgradedTo`, with auto-switch
    /// on and running.
    private func makeRunningForUpgrade(upgradedTo: String) async -> (ClaudeSwapStatusViewModel, AutoSwitchHost, FakeAutoSpawner) {
        let probe = FakeLegacyProbe(secondaryLegacyOff)
        let version = Mutex("1.2.0")
        let runner = FakeRunner { command in
            let ok = { (out: String) in ProcessResult(exitCode: 0, stdout: Data(out.utf8), stderr: Data()) }
            switch command.arguments.first {
            case "--version": return ok("cswap \(version.withLock { $0 })\n")
            case "upgrade":
                version.withLock { $0 = upgradedTo }
                return ok("done\n")
            default: return ok("")
            }
        }
        let store = SettingsStore(url: tempURL("settings.json"))
        try? await store.save(WaxwaneSettings(lastUpdateCheck: ManualClock().now()))
        let spawner = FakeAutoSpawner()
        let autoSwitch = AutoSwitchHost(
            spawner: spawner, locator: FakeLocator(), notifier: RecordingNotifier(),
            sleep: { try await InstantSleeper().sleep($0) }, onSwitch: {})
        let model = ClaudeSwapStatusViewModel(
            manager: ClaudeSwapManager(runner: runner, locator: FakeLocator(), http: FakeHTTP("{}"), legacyProbe: probe),
            settingsStore: store, autoSwitch: autoSwitch, now: { ManualClock().now() })
        autoSwitch.setEnabled(true)
        await model.refresh(force: false)
        await spawner.spawns.wait(for: 1)
        return (model, autoSwitch, spawner)
    }

    /// The running `cswap auto` is still the old claude-swap, so an upgrade restarts it.
    @Test func upgradeRestartsRunningAutoSwitch() async {
        let (model, autoSwitch, spawner) = await makeRunningForUpgrade(upgradedTo: "1.3.0")
        await model.upgrade()
        #expect(model.lastOutput == "Updated claude-swap from 1.2.0 to 1.3.0.")
        await spawner.spawns.wait(for: 2)
        #expect(spawner.processes[0].terminated)
        #expect(spawner.overlappingSpawns == 0)
        autoSwitch.setEnabled(false)
    }

    /// An upgrade that changed nothing leaves the running engine alone.
    @Test func unchangedUpgradeLeavesRunningAutoSwitchAlone() async {
        let (model, autoSwitch, spawner) = await makeRunningForUpgrade(upgradedTo: "1.2.0")
        await model.upgrade()
        #expect(model.lastOutput == "Already up to date (1.2.0). done\n")
        #expect(!spawner.processes[0].terminated)
        #expect(spawner.commands.count == 1)
        autoSwitch.setEnabled(false)
    }

    @Test func uvInstallSteps() async {
        let (h, _) = await makeStatus()
        #expect(h.model.uvInstallSteps == [
            "curl -LsSf https://astral.sh/uv/install.sh | sh", "uv tool install claude-swap",
        ])
    }
}
