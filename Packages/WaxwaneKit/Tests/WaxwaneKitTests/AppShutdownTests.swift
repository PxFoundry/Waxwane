import Foundation
import Synchronization
import Testing
@testable import WaxwaneKit

@MainActor
@Suite(.timeLimit(.minutes(1))) struct AppShutdownTests {
    private let temporary = TemporaryDirectories("waxwane-shutdown")

    /// A `codex login` that runs until its task is cancelled, then throws like `ProcessRunner`, calling
    /// `onCancel` as the cancellation arrives, which is when `ProcessRunner` sends SIGTERM.
    private final class HangingLoginRunner: ProcessRunning {
        let arrivals = Occurrences()
        let onCancel = Mutex<@Sendable () -> Void>({})

        func run(_ command: Command) async throws -> ProcessResult {
            arrivals.record()
            try await withTaskCancellationHandler {
                try await Task.sleep(for: .seconds(20))
            } onCancel: {
                onCancel.withLock { $0 }()
            }
            throw WaxwaneError.timeout
        }
    }

    /// Quitting blocks the main thread while `cswap auto` exits, so a sign-in is cancelled first:
    /// `codex login` then gets SIGTERM within that wait rather than after it.
    @Test func cancelsASignInBeforeStoppingAutoSwitch() async throws {
        let provider = FakeUsageProvider(agent: .codex, results: [.success([])])
        let coordinator = UsageCoordinator(providers: [provider], cache: FakeSnapshotCache())
        let runner = HangingLoginRunner()
        let enroller = CodexEnroller(
            store: CodexHomeStore(root: try temporary.make(), keychain: FakeCodexKeychain()), runner: runner, locator: FakeLocator(),
            connector: { _ in FakeCodexRPC() })
        let addAccount = AddAccountViewModel(actions: nil, enroller: enroller, coordinator: coordinator)
        let spawner = FakeAutoSpawner()
        let autoSwitch = AutoSwitchHost(
            spawner: spawner, locator: FakeLocator(), notifier: RecordingNotifier(), onSwitch: {})

        autoSwitch.setEnabled(true)
        await spawner.spawns.wait(for: 1)
        let engine = try #require(spawner.processes.first)
        let engineStoppedFirst = Mutex<Bool?>(nil)
        runner.onCancel.withLock { $0 = { engineStoppedFirst.withLock { $0 = engine.terminated } } }
        let signIn = Task { await addAccount.signInCodex() }
        await runner.arrivals.wait(for: 1)

        AppShutdown.shutDown(
            coordinator: coordinator, addAccount: addAccount, autoSwitch: autoSwitch, waitingUpTo: 2)
        await signIn.value

        #expect(engineStoppedFirst.withLock { $0 } == false)
        #expect(engine.terminated)
        #expect(autoSwitch.state == .off)
        #expect(addAccount.step == .failed("Sign-in was cancelled."))
    }
}
