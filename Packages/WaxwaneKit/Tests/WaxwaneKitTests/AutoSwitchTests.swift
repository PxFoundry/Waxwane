import Foundation
import Observation
import Testing
@testable import WaxwaneKit

@MainActor
@Suite(.timeLimit(.minutes(1))) struct AutoSwitchTests {
    private nonisolated static let switchLine =
        #"{"schemaVersion":1,"event":"switch","ts":"t","trigger":"at-limit","from":{"number":1,"email":"a"},"to":{"number":2,"email":"b@x"},"warnings":[],"dryRun":false}"#
    private nonisolated static let dryRunSwitchLine =
        #"{"schemaVersion":1,"event":"switch","ts":"t","trigger":"at-limit","from":{"number":1,"email":"a"},"to":{"number":2,"email":"b@x"},"warnings":[],"dryRun":true}"#
    private nonisolated static let warningLine =
        #"{"schemaVersion":1,"event":"config-warning","ts":"t","message":"unknown key"}"#

    private nonisolated static func errorLine(_ message: String) -> String {
        #"{"schemaVersion":1,"event":"error","ts":"t","message":"\#(message)","transient":true}"#
    }

    private struct Harness {
        let host: AutoSwitchHost
        let spawner: FakeAutoSpawner
        let notifier: RecordingNotifier
        let sleeper: InstantSleeper
        let switches: Occurrences
    }

    private func makeHost(
        spawner: FakeAutoSpawner = FakeAutoSpawner(),
        locator: FakeLocator = FakeLocator(),
        clock: ManualClock = ManualClock(),
        sleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) -> Harness {
        let notifier = RecordingNotifier()
        let sleeper = InstantSleeper()
        let switches = Occurrences()
        let host = AutoSwitchHost(
            spawner: spawner,
            locator: locator,
            notifier: notifier,
            now: { clock.now() },
            sleep: sleep ?? { try await sleeper.sleep($0) },
            onSwitch: { switches.record() }
        )
        return Harness(host: host, spawner: spawner, notifier: notifier, sleeper: sleeper, switches: switches)
    }

    private func waitForState(_ host: AutoSwitchHost, _ expected: AutoSwitchHost.State) async {
        for await state in Observations({ host.state }) where state == expected { return }
    }

    /// Lets queued main-actor work run, such as a superseded supervisor handling its child's exit.
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    // MARK: Decoding

    @Test func decodesEvents() {
        #expect(AutoSwitchEvent.decode(line: Self.switchLine)
            == .switched(trigger: "at-limit", fromNumber: 1, toNumber: 2, toEmail: "b@x", dryRun: false))
        #expect(AutoSwitchEvent.decode(line: "garbage") == nil)
        #expect(AutoSwitchEvent.decode(line: #"{"event":"poll"}"#) == .other("poll"))
    }

    @Test func decodesOtherEventKinds() {
        #expect(AutoSwitchEvent.decode(line:
            #"{"schemaVersion":1,"event":"switch","ts":"t","trigger":"manual","from":null,"to":{"number":3,"email":null},"warnings":[],"dryRun":false}"#)
            == .switched(trigger: "manual", fromNumber: nil, toNumber: 3, toEmail: nil, dryRun: false))
        #expect(AutoSwitchEvent.decode(line:
            #"{"schemaVersion":1,"event":"account-quarantined","ts":"t","number":2,"email":"b@x","reason":"auth failed"}"#)
            == .quarantined(number: 2, email: "b@x", reason: "auth failed"))
        #expect(AutoSwitchEvent.decode(line:
            #"{"schemaVersion":1,"event":"all-exhausted","ts":"t","earliestResetAt":"2026-12-05T18:00:00Z"}"#)
            == .allExhausted(earliestResetAt: "2026-12-05T18:00:00Z"))
        #expect(AutoSwitchEvent.decode(line: Self.warningLine) == .configWarning(message: "unknown key"))
        #expect(AutoSwitchEvent.decode(line: Self.errorLine("boom")) == .error(message: "boom"))
        #expect(AutoSwitchEvent.decode(line: #"{"schemaVersion":1,"event":"account-unquarantined","ts":"t"}"#)
            == .other("account-unquarantined"))
        #expect(AutoSwitchEvent.decode(line: #"{"schemaVersion":1,"ts":"t"}"#) == nil)
        #expect(AutoSwitchEvent.decode(line: "[1,2]") == nil)
    }

    // MARK: Error deduplication

    @Test func deduperIgnoresDigitsAndForgetsAfterAnHour() {
        let start = Date(timeIntervalSince1970: 1_796_000_000)
        var deduper = ErrorDeduper()
        let surfaced = [
            deduper.shouldSurface("failed 3 times", at: start),
            deduper.shouldSurface("failed 42 times", at: start.addingTimeInterval(10)),
            deduper.shouldSurface("failed again", at: start.addingTimeInterval(10)),
            deduper.shouldSurface("failed 5 times", at: start.addingTimeInterval(3599)),
            deduper.shouldSurface("failed 5 times", at: start.addingTimeInterval(3601)),
        ]
        #expect(surfaced == [true, false, true, false, true])
    }

    // MARK: Running

    @Test func spawnsCswapAuto() async throws {
        let h = makeHost()
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)

        let command = try #require(h.spawner.commands.first)
        #expect(command.executable == URL(filePath: "/fake/cswap"))
        #expect(command.arguments == ["auto", "--json"])
        #expect(command.environment == FakeLocator().childEnvironment)
        #expect(h.host.state == .running)
        h.host.setEnabled(false)
    }

    @Test func switchNotifiesAndRefreshes() async {
        let h = makeHost(spawner: FakeAutoSpawner { _ in FakeAutoProcess(lines: [Self.switchLine]) })
        h.host.setEnabled(true)
        await h.notifier.posts.wait(for: 1)

        #expect(h.notifier.notes == [.init(title: "Auto-switched account", body: "Switched to account 2 (b@x)")])
        #expect(h.switches.count == 1)
        h.host.setEnabled(false)
    }

    @Test func switchWithoutEmailOmitsIt() async {
        let line = #"{"schemaVersion":1,"event":"switch","ts":"t","trigger":"at-limit","from":null,"to":{"number":4,"email":null},"warnings":[],"dryRun":false}"#
        let h = makeHost(spawner: FakeAutoSpawner { _ in FakeAutoProcess(lines: [line]) })
        h.host.setEnabled(true)
        await h.notifier.posts.wait(for: 1)

        #expect(h.notifier.notes.map(\.body) == ["Switched to account 4"])
        h.host.setEnabled(false)
    }

    @Test func dryRunSwitchIgnored() async {
        let h = makeHost(spawner: FakeAutoSpawner { _ in
            FakeAutoProcess(lines: [Self.dryRunSwitchLine, Self.warningLine])
        })
        h.host.setEnabled(true)
        await h.notifier.posts.wait(for: 1)

        #expect(h.notifier.notes.map(\.title) == ["Configuration warning"])
        #expect(h.switches.count == 0)
        h.host.setEnabled(false)
    }

    @Test func otherEventsNotifyWithTheirTitles() async {
        let h = makeHost(spawner: FakeAutoSpawner { _ in
            FakeAutoProcess(lines: [
                #"{"schemaVersion":1,"event":"poll","ts":"t"}"#,
                "not json",
                #"{"schemaVersion":1,"event":"account-quarantined","ts":"t","number":2,"email":"b@x","reason":"auth failed"}"#,
                #"{"schemaVersion":1,"event":"all-exhausted","ts":"t","earliestResetAt":"2026-12-05T18:00:00Z"}"#,
                Self.warningLine,
                Self.errorLine("boom"),
            ])
        })
        h.host.setEnabled(true)
        await h.notifier.posts.wait(for: 4)

        #expect(h.notifier.notes.map(\.title)
            == ["Account quarantined", "All accounts exhausted", "Configuration warning", "Auto-switch error"])
        #expect(h.switches.count == 0)
        h.host.setEnabled(false)
    }

    @Test func duplicateErrorsSuppressedForAnHour() async {
        let process = FakeAutoProcess()
        let clock = ManualClock()
        let h = makeHost(spawner: FakeAutoSpawner { _ in process }, clock: clock)
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)

        // The host reads the clock when it handles a line, so each step waits for handling before
        // the clock moves. Events are handled in order, so a following warning shows an error was handled.
        process.emit(Self.errorLine("failed 3 times"))
        await h.notifier.posts.wait(for: 1)

        clock.advance(by: 60)
        process.emit(Self.errorLine("failed 4 times"))
        process.emit(Self.warningLine)
        await h.notifier.posts.wait(for: 2)
        #expect(h.notifier.notes.filter { $0.title == "Auto-switch error" }.count == 1)

        clock.advance(by: 3601 - 60)
        process.emit(Self.errorLine("failed 4 times"))
        process.emit(Self.warningLine)
        await h.notifier.posts.wait(for: 4)
        #expect(h.notifier.notes.filter { $0.title == "Auto-switch error" }.count == 2)
        h.host.setEnabled(false)
    }

    // MARK: Failures

    @Test func stopsAfterFiveFailures() async {
        let h = makeHost(spawner: FakeAutoSpawner { _ in FakeAutoProcess(exitCode: 1) })
        h.host.setEnabled(true)
        await waitForState(h.host, .stopped(reason: "cswap auto exited with status 1"))

        #expect(h.sleeper.durations == [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])
        #expect(h.spawner.commands.count == 5)
    }

    @Test func longRunResetsBackoff() async {
        let clock = ManualClock()
        let h = makeHost(
            spawner: FakeAutoSpawner { index in index == 3 ? FakeAutoProcess() : FakeAutoProcess(exitCode: 1) },
            clock: clock)
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 4)

        clock.advance(by: 60)
        h.spawner.processes[3].exit(1)
        await waitForState(h.host, .stopped(reason: "cswap auto exited with status 1"))

        let delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(1), .seconds(2), .seconds(4), .seconds(8)]
        #expect(h.sleeper.durations == delays)
        #expect(h.spawner.commands.count == 8)
    }

    @Test func missingCswapStopsWithoutRetrying() async {
        let h = makeHost(locator: FakeLocator(found: false))
        h.host.setEnabled(true)
        await waitForState(h.host, .stopped(reason: "cswap not found"))

        #expect(h.spawner.commands.isEmpty)
        #expect(h.sleeper.durations.isEmpty)
    }

    @Test func restartClearsFailuresAndRunsAgain() async {
        let h = makeHost(spawner: FakeAutoSpawner { index in index < 5 ? FakeAutoProcess(exitCode: 1) : FakeAutoProcess() })
        h.host.setEnabled(true)
        await waitForState(h.host, .stopped(reason: "cswap auto exited with status 1"))

        h.host.restart()
        await h.spawner.spawns.wait(for: 6)
        #expect(h.host.state == .running)
        #expect(h.sleeper.durations.count == 4)

        h.host.restart()
        await h.spawner.spawns.wait(for: 7)
        #expect(h.spawner.processes[5].terminated)
        #expect(!h.spawner.processes[6].terminated)
        #expect(h.host.state == .running)

        // The terminated child's exit was asked for: it is neither a failure nor a reason to respawn.
        await settle()
        #expect(h.spawner.commands.count == 7)
        #expect(h.sleeper.durations.count == 4)
        #expect(h.spawner.overlappingSpawns == 0)
        #expect(h.host.state == .running)
        h.host.setEnabled(false)
    }

    enum Cycle: CaseIterable, Sendable {
        case restart, restartTwice, disableThenEnable, blockThenUnblock
    }

    @Test(arguments: Cycle.allCases)
    func newChildWaitsForOldChildToExit(_ cycle: Cycle) async {
        // Each child keeps running after SIGTERM until the test lets it exit.
        let h = makeHost(spawner: FakeAutoSpawner { _ in FakeAutoProcess(exitsOnTerminate: false) })
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)

        switch cycle {
        case .restart:
            h.host.restart()
        case .restartTwice:
            h.host.restart()
            await settle()
            h.host.restart()
        case .disableThenEnable:
            h.host.setEnabled(false)
            h.host.setEnabled(true)
        case .blockThenUnblock:
            h.host.setBlocked("claude-swap menu bar is running")
            h.host.setBlocked(nil)
        }
        #expect(h.spawner.processes[0].terminated)
        await settle()
        #expect(h.spawner.commands.count == 1)
        #expect(h.host.state == .starting)

        h.spawner.processes[0].exit(FakeAutoProcess.terminatedStatus)
        await h.spawner.spawns.wait(for: 2)
        #expect(h.spawner.overlappingSpawns == 0)
        #expect(h.host.state == .running)

        await settle()
        #expect(h.spawner.commands.count == 2)
        #expect(h.sleeper.durations.isEmpty)
        h.host.setEnabled(false)
    }

    @Test(arguments: [false, true])
    func haltDuringBackoffDoesNotRespawn(byBlocking: Bool) async {
        let sleeper = GatedSleeper()
        let h = makeHost(
            spawner: FakeAutoSpawner { _ in FakeAutoProcess(exitCode: 1) },
            sleep: { try await sleeper.sleep($0) })
        h.host.setEnabled(true)
        await sleeper.sleeps.wait(for: 1)
        #expect(h.host.state == .starting)

        if byBlocking {
            h.host.setBlocked("claude-swap menu bar is running")
        } else {
            h.host.setEnabled(false)
        }
        // The backoff sleep ends normally, as if it was already finishing when the host halted.
        sleeper.release()
        await sleeper.wakes.wait(for: 1)
        await settle()

        #expect(h.spawner.commands.count == 1)
        #expect(sleeper.durations == [.seconds(1)])
        #expect(h.host.state == (byBlocking ? .blocked(reason: "claude-swap menu bar is running") : .off))
    }

    // MARK: Enabling and blocking

    @Test func blockedDoesNotSpawn() async {
        let h = makeHost()
        h.host.setBlocked("claude-swap menu bar is running")
        h.host.setEnabled(true)
        await Task.yield()

        #expect(h.spawner.commands.isEmpty)
        #expect(h.host.state == .blocked(reason: "claude-swap menu bar is running"))
    }

    @Test func blockingTerminatesAndUnblockingResumes() async {
        let h = makeHost()
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)

        h.host.setBlocked("claude-swap menu bar is running")
        #expect(h.spawner.processes[0].terminated)
        #expect(h.host.state == .blocked(reason: "claude-swap menu bar is running"))

        h.host.setBlocked(nil)
        await h.spawner.spawns.wait(for: 2)
        #expect(h.host.state == .running)
        #expect(h.sleeper.durations.isEmpty)
        h.host.setEnabled(false)
    }

    @Test func disableTerminates() async {
        let h = makeHost()
        #expect(h.host.state == .off)
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)

        h.host.setEnabled(false)
        #expect(h.spawner.processes[0].terminated)
        #expect(h.host.state == .off)

        // The terminated child's exit is expected, so it is not retried.
        await settle()
        #expect(h.spawner.commands.count == 1)
        #expect(h.sleeper.durations.isEmpty)
        #expect(h.host.state == .off)
    }
}
