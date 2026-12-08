import Foundation
import Observation
import Synchronization
import Testing
@testable import WaxwaneKit

/// An ordered record of provider fetches and Claude actions, shared by the fakes below.
private final class OrbitEventLog: Sendable {
    private let recorded = Mutex<[String]>([])
    var events: [String] { recorded.withLock { $0 } }
    func append(_ event: String) { recorded.withLock { $0.append(event) } }
}

private final class LoggingProvider: UsageProvider {
    let agent: Agent
    let accounts: [Account]
    let log: OrbitEventLog
    private let failing = Mutex(false)

    init(agent: Agent, accounts: [Account], log: OrbitEventLog) {
        self.agent = agent
        self.accounts = accounts
        self.log = log
    }

    /// Makes every later fetch fail.
    func startFailing() { failing.withLock { $0 = true } }

    func accounts(detail: FetchDetail) async throws -> [Account] {
        log.append("refresh(\(detail))")
        if failing.withLock({ $0 }) { throw WaxwaneError.timeout }
        return accounts
    }
}

private final class RecordingClaudeActions: ClaudeAccountActions {
    let log: OrbitEventLog
    private let failure: Mutex<WaxwaneError?>

    init(log: OrbitEventLog, failure: WaxwaneError? = nil) {
        self.log = log
        self.failure = Mutex(failure)
    }

    private func record(_ event: String) throws {
        log.append(event)
        if let error = failure.withLock({ $0 }) { throw error }
    }

    func switchTo(number: Int) async throws { try record("switchTo(\(number))") }
    func rotate(_ s: SwitchStrategy) async throws { try record("rotate(\(s))") }
    func addCurrentLogin() async throws { try record("addCurrentLogin") }
    func addSetupToken(_ token: String, email: String?) async throws { try record("addSetupToken") }
    func remove(number: Int) async throws { try record("remove(\(number))") }
    func setAlias(number: Int, alias: String?) async throws {
        try record("setAlias(\(number), \(alias ?? "nil"))")
    }
    func setDisabled(number: Int, _ disabled: Bool) async throws { try record("setDisabled(\(number), \(disabled))") }
    func autoSwitchThreshold() async throws -> Int { 90 }
    func setAutoSwitchThreshold(_ pct: Int) async throws {}
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct OrbitViewModelTests {
    private struct Harness {
        let model: OrbitViewModel
        let coordinator: UsageCoordinator
        let autoSwitch: AutoSwitchHost
        let log: OrbitEventLog
        let codexProvider: LoggingProvider
        let clock: ManualClock
        let settings: () -> WaxwaneSettings
        let saves: () -> [WaxwaneSettings]
    }

    private func makeHarness(
        accounts: [Account]? = nil,
        actions: Bool = true,
        failure: WaxwaneError? = nil,
        locator: FakeLocator = FakeLocator()
    ) async -> Harness {
        let clock = ManualClock()
        let log = OrbitEventLog()
        let accounts = accounts ?? PreviewFixtures.snapshot(now: clock.now()).accounts
        let codexProvider = LoggingProvider(agent: .codex, accounts: accounts.filter { $0.agent == .codex }, log: log)
        let coordinator = UsageCoordinator(
            providers: [LoggingProvider(agent: .claudeCode, accounts: accounts.filter { $0.agent == .claudeCode }, log: log),
                        codexProvider],
            cache: FakeSnapshotCache(),
            now: { clock.now() })
        await coordinator.refresh(detail: .background)
        let autoSwitch = AutoSwitchHost(
            spawner: FakeAutoSpawner(), locator: locator, notifier: RecordingNotifier(),
            sleep: { try await InstantSleeper().sleep($0) }, onSwitch: {})

        final class Store {
            var settings = WaxwaneSettings()
            var saves: [WaxwaneSettings] = []
        }
        let store = Store()
        let model = OrbitViewModel(
            coordinator: coordinator,
            actions: actions ? RecordingClaudeActions(log: log, failure: failure) : nil,
            autoSwitch: autoSwitch,
            settings: { store.settings },
            updateSettings: { change in
                change(&store.settings)
                store.saves.append(store.settings)
            },
            claudeSwapState: { .installed(version: "1.2.0") },
            updateAvailable: { nil },
            now: { clock.now() })
        return Harness(
            model: model, coordinator: coordinator, autoSwitch: autoSwitch, log: log,
            codexProvider: codexProvider, clock: clock,
            settings: { store.settings }, saves: { store.saves })
    }

    /// Events after the initial refresh that populated the coordinator.
    private func actionEvents(_ h: Harness) -> [String] {
        Array(h.log.events.dropFirst(2))
    }

    private let work = AccountID.claude(number: 2, email: "work@example.com")

    @Test func showsSnapshot() async {
        let h = await makeHarness()
        #expect(h.model.hero?.name == "Personal")
        #expect(h.model.rows.map(\.title) == ["Claude · Work", "Codex · Personal"])
        #expect(!h.model.isEmpty)
        #expect(h.model.statusLine == nil)
        #expect(h.model.footer.updatedText == "Updated just now")
        #expect(h.model.menuBar == MenuBarPresentation(
            glyphFraction: 0.38, text: "38% used · 62% weekly", attention: false))
    }

    @Test func emptySnapshot() async {
        let h = await makeHarness(accounts: [])
        #expect(h.model.isEmpty)
        #expect(h.model.hero == nil)
        #expect(h.model.rows.isEmpty)
    }

    @Test func switchCallsActionThenRefreshes() async {
        let h = await makeHarness()
        await h.model.switchTo(work)
        // One full refresh per provider, after the action.
        #expect(actionEvents(h) == ["switchTo(2)", "refresh(full)", "refresh(full)"])
        #expect(h.model.actionError == nil)
    }

    @Test func rotateCallsActionThenRefreshes() async {
        let h = await makeHarness()
        await h.model.rotate(.best)
        #expect(actionEvents(h) == ["rotate(best)", "refresh(full)", "refresh(full)"])
    }

    @Test func otherActionsRefreshOnSuccess() async {
        let h = await makeHarness()
        await h.model.remove(work)
        await h.model.toggleDisabled(work)
        await h.model.refreshCredentials()
        await h.model.setAlias(work, "  Day job ")
        await h.model.setAlias(work, "   ")
        #expect(actionEvents(h).filter { $0 != "refresh(full)" } == [
            "remove(2)", "setDisabled(2, true)", "addCurrentLogin", "setAlias(2, Day job)", "setAlias(2, nil)",
        ])
        #expect(actionEvents(h).filter { $0 == "refresh(full)" }.count == 10)
    }

    /// Saving the alias it already has, or clearing an alias that isn't set, runs nothing.
    @Test func unchangedAliasIsNotSaved() async {
        let h = await makeHarness()
        await h.model.setAlias(work, " Work ")
        #expect(actionEvents(h).isEmpty)
        #expect(h.model.actionError == nil)

        var noAlias = PreviewFixtures.snapshot(now: ManualClock().now()).accounts
        noAlias[1].alias = nil
        noAlias[1].displayName = "work"
        let bare = await makeHarness(accounts: noAlias)
        await bare.model.setAlias(work, "  ")
        #expect(actionEvents(bare).isEmpty)
        await bare.model.setAlias(work, "Work")
        #expect(actionEvents(bare).filter { $0 != "refresh(full)" } == ["setAlias(2, Work)"])
    }

    /// Dates and times follow later changes to the user's locale, time zone and 12/24-hour setting.
    @Test func formatterFollowsSystemSettings() async {
        let h = await makeHarness()
        #expect(h.model.formatter.locale == Locale.autoupdatingCurrent)
        #expect(h.model.formatter.calendar == Calendar.autoupdatingCurrent)
    }

    /// Claude read live, Codex still from the cache: the footer words the saved Codex reading's age,
    /// never the live Claude reading's.
    private func footerWithLiveClaudeAndCachedCodex(codexStatus: AccountStatus) async -> FooterModel {
        let clock = ManualClock()
        let log = OrbitEventLog()
        let all = PreviewFixtures.snapshot(now: clock.now()).accounts
        var codex = all.filter { $0.agent == .codex }
        codex[0].status = codexStatus
        let cache = FakeSnapshotCache(Snapshot(
            accounts: codex, takenAt: clock.now().addingTimeInterval(-2 * 3600),
            updatedAt: [.codex: clock.now().addingTimeInterval(-2 * 3600)]))
        let coordinator = UsageCoordinator(
            providers: [LoggingProvider(agent: .claudeCode, accounts: all.filter { $0.agent == .claudeCode }, log: log)],
            cache: cache, now: { clock.now() })
        await coordinator.loadCached()
        await coordinator.refresh(detail: .background)
        clock.advance(by: 10 * 60)
        let model = OrbitViewModel(
            coordinator: coordinator, actions: nil,
            autoSwitch: AutoSwitchHost(
                spawner: FakeAutoSpawner(), locator: FakeLocator(), notifier: RecordingNotifier(),
                sleep: { try await InstantSleeper().sleep($0) }, onSwitch: {}),
            settings: { WaxwaneSettings() }, updateSettings: { _ in },
            claudeSwapState: { .installed(version: "1.2.0") }, updateAvailable: { nil }, now: { clock.now() })
        return model.footer
    }

    @Test func savedDataAgeIsTheCachedAgentsNotTheLiveOnes() async {
        let footer = await footerWithLiveClaudeAndCachedCodex(codexStatus: .ok)
        #expect(footer.updatedText == "Saved data from 2h ago")
    }

    @Test func savedDataWithoutAnAgeDoesNotUseTheLiveAgentsAge() async {
        let footer = await footerWithLiveClaudeAndCachedCodex(codexStatus: .sessionLog)
        #expect(footer.updatedText == "Showing saved data")
    }

    @Test func emptyRPCMessageGetsFallbackText() async {
        let h = await makeHarness(failure: .rpc(code: -32000, message: ""))
        await h.model.switchTo(work)
        #expect(h.model.actionError == "The request failed (code -32000)")
    }

    @Test func userMessageCoversEveryError() {
        #expect(userMessage(for: WaxwaneError.executableNotFound("cswap")) == "cswap wasn't found")
        #expect(userMessage(for: WaxwaneError.commandFailed(command: "cswap x", message: "")) == "cswap x failed")
        #expect(userMessage(for: WaxwaneError.commandFailed(command: "cswap x", message: "nope")) == "nope")
        #expect(userMessage(for: WaxwaneError.unsupportedSchema(3)) == "claude-swap version not supported")
        #expect(userMessage(for: WaxwaneError.decoding("bad")) == "Unexpected response: bad")
        #expect(userMessage(for: WaxwaneError.rpc(code: 1, message: "boom")) == "boom")
        #expect(userMessage(for: WaxwaneError.rpc(code: 7, message: "")) == "The request failed (code 7)")
        #expect(userMessage(for: WaxwaneError.timeout) == "Timed out")
        #expect(userMessage(for: WaxwaneError.duplicateCodexAccount(email: "a@b.c")) == "a@b.c is already added")
        #expect(userMessage(for: WaxwaneError.loginCancelled) == "Login cancelled")
        #expect(userMessage(for: WaxwaneError.codexMainUnverified) == "Couldn't verify your main Codex account; try again.")
        struct Other: LocalizedError { var errorDescription: String? { "other" } }
        #expect(userMessage(for: Other()) == "other")
    }

    @Test func toggleDisabledReEnablesAPausedAccount() async {
        var accounts = PreviewFixtures.snapshot(now: ManualClock().now()).accounts
        accounts[1].isDisabled = true
        let h = await makeHarness(accounts: accounts)
        await h.model.toggleDisabled(work)
        #expect(actionEvents(h).first == "setDisabled(2, false)")
    }

    @Test func actionErrorIsShown() async {
        let h = await makeHarness(failure: .commandFailed(command: "cswap switch 2 --json", message: "No such account"))
        await h.model.switchTo(work)
        #expect(h.model.actionError == "No such account")
        #expect(actionEvents(h) == ["switchTo(2)"])
    }

    @Test func actionErrorClearsOnNextAction() async {
        let h = await makeHarness()
        await h.model.setAlias(work, "-x")
        #expect(h.model.actionError == "Aliases can't start with “-”")
        await h.model.rotate(.next)
        #expect(h.model.actionError == nil)
    }

    @Test func aliasStartingWithDashIsRejected() async {
        let h = await makeHarness()
        await h.model.setAlias(work, "  --unset")
        #expect(h.model.actionError == "Aliases can't start with “-”")
        #expect(actionEvents(h).isEmpty)
    }

    @Test func nonClaudeAccountIsRejected() async {
        let h = await makeHarness()
        await h.model.switchTo(.codexMain)
        #expect(h.model.actionError == "This Codex account cannot be switched")
        await h.model.remove(AccountID.claude(number: 9, email: "gone@example.com"))
        #expect(h.model.actionError == "That account isn't managed by claude-swap")
        #expect(actionEvents(h).isEmpty)
    }

    @Test func codexAccountThatLeftTheSnapshotGetsACodexMessage() async {
        let h = await makeHarness()
        await h.model.switchTo(.codex(homeID: UUID().uuidString))
        #expect(h.model.actionError == "That Codex account is no longer listed. Refresh and try again.")
        #expect(actionEvents(h).isEmpty)
    }

    @Test func missingClaudeSwapBlocksActions() async {
        let h = await makeHarness(actions: false)
        await h.model.switchTo(work)
        #expect(h.model.actionError == "claude-swap isn't set up")
        await h.model.rotate(.best)
        #expect(h.model.actionError == "claude-swap isn't set up")
        await h.model.refreshCredentials()
        #expect(h.model.actionError == "claude-swap isn't set up")
        #expect(actionEvents(h).isEmpty)
    }

    /// An action refetches a provider that was already fetching, however recently that fetch started:
    /// it may predate the action.
    @Test func actionRefetchesAProviderAlreadyFetching() async {
        let gate = FetchGate()
        let workAccount = Account(id: work, agent: .claudeCode, displayName: "Work", claudeNumber: 2)
        let provider = FakeUsageProvider(agent: .claudeCode, results: [.success([workAccount])], gate: gate)
        let coordinator = UsageCoordinator(
            providers: [provider], cache: FakeSnapshotCache(Snapshot(accounts: [workAccount], takenAt: .distantPast)),
            now: { ManualClock().now() })
        await coordinator.loadCached()
        let log = OrbitEventLog()
        let model = OrbitViewModel(
            coordinator: coordinator, actions: RecordingClaudeActions(log: log),
            autoSwitch: AutoSwitchHost(
                spawner: FakeAutoSpawner(), locator: FakeLocator(), notifier: RecordingNotifier(), onSwitch: {}),
            settings: { WaxwaneSettings() }, updateSettings: { _ in },
            claudeSwapState: { .installed(version: "1.2.0") }, updateAvailable: { nil })

        // A detailed read in flight, as when the panel has just opened.
        let inFlight = Task { await coordinator.refresh(detail: .full) }
        await gate.arrivals.wait(for: 1)
        await model.switchTo(work)
        gate.open()
        await inFlight.value
        #expect(log.events == ["switchTo(2)"])
        #expect(await provider.details == [.full, .full])
    }

    /// The panel opening fires two triggers close together (appearing, then its window becoming key);
    /// together they ask for one detailed refresh.
    @Test func panelOpeningAsksForOneRefresh() async {
        let h = await makeHarness()
        await h.model.panelOpened()
        h.clock.advance(by: 0.2)
        await h.model.panelOpened()
        #expect(actionEvents(h) == ["refresh(full)", "refresh(full)"])

        h.clock.advance(by: 30)
        await h.model.panelOpened()
        #expect(actionEvents(h) == ["refresh(full)", "refresh(full)", "refresh(full)", "refresh(full)"])
    }

    @Test func toggleDisplayPersists() async {
        let h = await makeHarness()
        h.model.toggleDisplayMode()
        #expect(h.saves().map(\.displayMode) == [.remaining])
        #expect(h.model.footer.displayLabel == "Display: Remaining")
        #expect(h.model.hero?.ringCaption == "5h left")
        h.model.toggleDisplayMode()
        #expect(h.saves().map(\.displayMode) == [.remaining, .used])
    }

    @Test func missingClaudeSwapWinsOverUnknownAccount() async {
        let h = await makeHarness(accounts: [], actions: false)
        let gone = AccountID.claude(number: 9, email: "gone@example.com")
        await h.model.switchTo(gone)
        #expect(h.model.actionError == "claude-swap isn't set up")
        await h.model.remove(gone)
        #expect(h.model.actionError == "claude-swap isn't set up")
        await h.model.toggleDisabled(gone)
        #expect(h.model.actionError == "claude-swap isn't set up")
        await h.model.setAlias(gone, "New")
        #expect(h.model.actionError == "claude-swap isn't set up")
        await h.model.setAlias(gone, "-x")
        #expect(h.model.actionError == "claude-swap isn't set up")
        #expect(actionEvents(h).isEmpty)
    }

    @Test func footerGoesStaleWhileOneProviderKeepsFailing() async {
        let h = await makeHarness()
        h.codexProvider.startFailing()
        for _ in 0..<4 {
            h.clock.advance(by: 5 * 60)
            await h.coordinator.refresh(detail: .background)
        }
        // Claude refreshed just now, but Codex last succeeded 20 minutes ago.
        #expect(h.coordinator.lastLiveUpdate == h.clock.now())
        #expect(h.model.footer.isStale)
        #expect(h.model.footer.updatedText == "Updated 20m ago · stale")
        #expect(h.model.menuBar.attention)
    }

    /// Launch with a two-hour-old cache while `cswap list` fails: the panel says the data is saved
    /// and old, the menu bar is tinted, and the Claude error is shown.
    @Test func cachedClaudeDataWithFailingReadIsFlagged() async {
        let clock = ManualClock()
        let accounts = PreviewFixtures.snapshot(now: clock.now()).accounts
        let cache = FakeSnapshotCache(Snapshot(accounts: accounts, takenAt: clock.now().addingTimeInterval(-2 * 3600)))
        let log = OrbitEventLog()
        let claude = LoggingProvider(agent: .claudeCode, accounts: [], log: log)
        claude.startFailing()
        let coordinator = UsageCoordinator(
            providers: [claude, LoggingProvider(agent: .codex, accounts: accounts.filter { $0.agent == .codex }, log: log)],
            cache: cache, now: { clock.now() })
        await coordinator.loadCached()
        await coordinator.refresh(detail: .background)
        let model = OrbitViewModel(
            coordinator: coordinator, actions: nil,
            autoSwitch: AutoSwitchHost(
                spawner: FakeAutoSpawner(), locator: FakeLocator(), notifier: RecordingNotifier(), onSwitch: {}),
            settings: { WaxwaneSettings() }, updateSettings: { _ in },
            claudeSwapState: { .installed(version: "1.2.0") }, updateAvailable: { nil }, now: { clock.now() })

        #expect(model.hero?.name == "Personal")
        #expect(model.footer.updatedText == "Saved data from 2h ago")
        #expect(model.footer.isStale)
        #expect(model.statusLine == StatusLine(
            text: "Couldn't read Claude usage — Timed out", action: nil, isAttention: true))
        #expect(model.menuBar.attention)
    }

    @Test func menuBarAttentionWhenStoppedOrStale() async {
        let stale = await makeHarness()
        #expect(!stale.model.menuBar.attention)
        stale.clock.advance(by: 16 * 60)
        #expect(stale.model.footer.isStale)
        #expect(stale.model.menuBar.attention)

        let stopped = await makeHarness(locator: FakeLocator(found: false))
        stopped.autoSwitch.setEnabled(true)
        // Any stop is attention, whatever its reason says.
        for await state in Observations({ stopped.autoSwitch.state }) {
            if case .stopped = state { break }
        }
        #expect(stopped.model.statusLine?.isAttention == true)
        #expect(stopped.model.menuBar.attention)
    }
}
