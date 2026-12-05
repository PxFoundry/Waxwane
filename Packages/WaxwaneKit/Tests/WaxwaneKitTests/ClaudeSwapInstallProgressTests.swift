import Foundation
import Observation
import Synchronization
import Testing
@testable import WaxwaneKit

/// Plays a claude-swap install: `uv tool install` prints `progress` and then waits for the test to
/// call `finish()` before exiting with `stdout`. Other commands answer as an installed claude-swap.
private final class InstallScript: ProcessRunning {
    private let progress: [String]
    private let stdout: String
    private let finished = Occurrences()

    init(progress: [String], stdout: String) {
        self.progress = progress
        self.stdout = stdout
    }

    func finish() {
        finished.record()
    }

    func run(_ command: Command) async throws -> ProcessResult {
        try await run(command) { _ in }
    }

    func run(_ command: Command, onOutputLine: @escaping @Sendable (String) -> Void) async throws -> ProcessResult {
        switch command.arguments.first {
        case "tool":
            progress.forEach(onOutputLine)
            await finished.wait(for: 1)
            return ProcessResult(exitCode: 0, stdout: Data(stdout.utf8), stderr: Data(progress.joined(separator: "\n").utf8))
        case "--version":
            return ProcessResult(exitCode: 0, stdout: Data("cswap 1.2.0\n".utf8), stderr: Data())
        default:
            return ProcessResult(exitCode: 0, stdout: Data("Menu bar service is not installed.".utf8), stderr: Data())
        }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct ClaudeSwapInstallProgressTests {
    private func makeModel(_ script: InstallScript) async -> ClaudeSwapStatusViewModel {
        let store = SettingsStore(
            url: FileManager.default.temporaryDirectory.appending(path: "waxwane-install-\(UUID().uuidString)/settings.json"))
        try? await store.save(WaxwaneSettings(lastUpdateCheck: ManualClock().now()))
        let autoSwitch = AutoSwitchHost(
            spawner: FakeAutoSpawner(), locator: FakeLocator(), notifier: RecordingNotifier(),
            sleep: { try await InstantSleeper().sleep($0) }, onSwitch: {})
        return ClaudeSwapStatusViewModel(
            manager: ClaudeSwapManager(runner: script, locator: FakeLocator(), http: FakeHTTP("{}")),
            settingsStore: store, autoSwitch: autoSwitch, now: { ManualClock().now() })
    }

    private func waitForOutput(_ model: ClaudeSwapStatusViewModel, _ expected: String) async {
        for await output in Observations({ model.lastOutput }) where output == expected { return }
    }

    /// Spec §7.4: the install's progress shows while it runs.
    @Test func installShowsProgressWhileItRuns() async {
        let script = InstallScript(progress: ["Resolved 3 packages in 120ms", "Installed 1 executable: cswap"], stdout: "done\n")
        let model = await makeModel(script)
        let install = Task { await model.install() }

        await waitForOutput(model, "Resolved 3 packages in 120ms\nInstalled 1 executable: cswap")
        #expect(model.busy)
        script.finish()
        await install.value

        // Once finished, the output is the command's own, as before.
        #expect(model.lastOutput == "done\n")
        #expect(!model.busy)
    }

    /// uv prints nothing on stdout, so the progress stays as the final output.
    @Test func progressStaysWhenTheInstallPrintsNothingElse() async {
        let script = InstallScript(progress: ["Resolved 3 packages in 120ms"], stdout: "")
        let model = await makeModel(script)
        let install = Task { await model.install() }
        await waitForOutput(model, "Resolved 3 packages in 120ms")
        script.finish()
        await install.value
        #expect(model.lastOutput == "Resolved 3 packages in 120ms")
    }
}
