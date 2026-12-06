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

    /// Removes its pidfile when the test is done with it.
    private final class Harness {
        let host: AutoSwitchHost
        let spawner: FakeAutoSpawner
        let notifier: RecordingNotifier
        let sleeper: InstantSleeper
        let switches: Occurrences
        let pidFile: AutoSwitchPIDFile

        init(
            host: AutoSwitchHost, spawner: FakeAutoSpawner, notifier: RecordingNotifier, sleeper: InstantSleeper,
            switches: Occurrences, pidFile: AutoSwitchPIDFile
        ) {
            self.host = host
            self.spawner = spawner
            self.notifier = notifier
            self.sleeper = sleeper
            self.switches = switches
            self.pidFile = pidFile
        }

        deinit {
            try? FileManager.default.removeItem(at: pidFile.url)
        }
    }

    private func makeHost(
        spawner: FakeAutoSpawner = FakeAutoSpawner(),
        locator: FakeLocator = FakeLocator(),
        clock: ManualClock = ManualClock(),
        sleep: (@Sendable (Duration) async throws -> Void)? = nil,
        outputGrace: Duration = .seconds(2),
        reapOrphans: @escaping @Sendable () async -> Void = {}
    ) -> Harness {
        let notifier = RecordingNotifier()
        let sleeper = InstantSleeper()
        let switches = Occurrences()
        let pidFile = AutoSwitchPIDFile(
            url: FileManager.default.temporaryDirectory.appending(path: "waxwane-auto-\(UUID().uuidString).pid"),
            inspector: FakeStartTimes())
        let host = AutoSwitchHost(
            spawner: spawner,
            locator: locator,
            notifier: notifier,
            pidFile: pidFile,
            now: { clock.now() },
            sleep: sleep ?? { try await sleeper.sleep($0) },
            outputGrace: outputGrace,
            reapOrphans: reapOrphans,
            onSwitch: { switches.record() }
        )
        return Harness(
            host: host, spawner: spawner, notifier: notifier, sleeper: sleeper, switches: switches, pidFile: pidFile)
    }

    private func waitForState(_ host: AutoSwitchHost, _ expected: AutoSwitchHost.State) async {
        for await state in Observations({ host.state }) where state == expected { return }
    }

    /// Gives a misbehaving host the chance to act where correct behaviour is for nothing to happen and
    /// there is no event to wait for, such as spawning before the old child has exited.
    private func yieldToHost() async {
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

    @Test func emptyEmailsAreTreatedAsMissing() async {
        let lines = [
            #"{"schemaVersion":1,"event":"switch","ts":"t","trigger":"at-limit","from":null,"to":{"number":4,"email":""},"warnings":[],"dryRun":false}"#,
            #"{"schemaVersion":1,"event":"account-quarantined","ts":"t","number":2,"email":"","reason":"auth failed"}"#,
        ]
        #expect(AutoSwitchEvent.decode(line: lines[0])
            == .switched(trigger: "at-limit", fromNumber: nil, toNumber: 4, toEmail: nil, dryRun: false))
        #expect(AutoSwitchEvent.decode(line: lines[1]) == .quarantined(number: 2, email: nil, reason: "auth failed"))

        let h = makeHost(spawner: FakeAutoSpawner { _ in FakeAutoProcess(lines: lines) })
        h.host.setEnabled(true)
        await h.notifier.posts.wait(for: 2)
        #expect(h.notifier.notes.map(\.body) == ["Switched to account 4", "Account 2 was quarantined: auth failed"])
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
        #expect(h.pidFile.read() == nil)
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

    /// A grandchild holding stdout open doesn't hide the child's exit: the host restarts as usual.
    @Test func exitIsSeenWhileOutputStaysOpen() async {
        let h = makeHost(outputGrace: .milliseconds(200))
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)

        // Events before the exit are handled; waiting for this one keeps the test off the grace period.
        h.spawner.processes[0].emit(Self.warningLine)
        await h.notifier.posts.wait(for: 1)
        h.spawner.processes[0].exit(1, closingOutput: false)
        await h.spawner.spawns.wait(for: 2)
        #expect(h.sleeper.durations == [.seconds(1)])
        #expect(h.notifier.notes.map(\.title) == ["Configuration warning"])
        #expect(h.spawner.overlappingSpawns == 0)
        h.host.setEnabled(false)
    }

    @Test func spawnFailureStops() async {
        let h = makeHost(spawner: FakeAutoSpawner(spawnError: .commandFailed(command: "/fake/cswap", message: "Permission denied")))
        h.host.setEnabled(true)
        await waitForState(h.host, .stopped(reason: "Couldn't start cswap auto: Permission denied"))

        #expect(h.spawner.commands.count == 1)
        #expect(h.sleeper.durations.isEmpty)
        #expect(h.pidFile.read() == nil)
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
        await h.host.waitForRetiredSupervisors()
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
            h.host.restart()
        case .disableThenEnable:
            h.host.setEnabled(false)
            h.host.setEnabled(true)
        case .blockThenUnblock:
            h.host.setBlocked("claude-swap menu bar is running")
            h.host.setBlocked(nil)
        }
        #expect(h.spawner.processes[0].terminated)
        await yieldToHost()
        #expect(h.spawner.commands.count == 1)
        #expect(h.host.state == .starting)

        h.spawner.processes[0].exit(FakeAutoProcess.terminatedStatus)
        await h.spawner.spawns.wait(for: 2)
        #expect(h.spawner.overlappingSpawns == 0)
        #expect(h.host.state == .running)

        await h.host.waitForRetiredSupervisors()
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
        await h.host.waitForRetiredSupervisors()

        #expect(h.spawner.commands.count == 1)
        #expect(sleeper.durations == [.seconds(1)])
        #expect(h.host.state == (byBlocking ? .blocked(reason: "claude-swap menu bar is running") : .off))
    }

    // MARK: Pidfile

    /// The pidfile names the running child, so a later launch can stop it if Waxwane dies without
    /// stopping it itself.
    @Test func pidFileNamesTheRunningChild() async {
        let h = makeHost()
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)
        #expect(h.pidFile.read() == .init(pid: 1000, startTime: FakeStartTimes.startTime(of: 1000)))

        h.host.restart()
        await h.spawner.spawns.wait(for: 2)
        #expect(h.pidFile.read() == .init(pid: 1001, startTime: FakeStartTimes.startTime(of: 1001)))

        h.host.setEnabled(false)
        await h.host.waitForRetiredSupervisors()
        #expect(h.pidFile.read() == nil)
    }

    /// A halted child keeps its record until it has actually exited.
    @Test func pidFileOutlivesHaltUntilTheChildExits() async {
        let h = makeHost(spawner: FakeAutoSpawner { _ in FakeAutoProcess(exitsOnTerminate: false, processIdentifier: 77) })
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)

        h.host.setBlocked("claude-swap menu bar is running")
        await yieldToHost()
        #expect(h.pidFile.read()?.pid == 77)

        h.spawner.processes[0].exit(FakeAutoProcess.terminatedStatus)
        await h.host.waitForRetiredSupervisors()
        #expect(h.pidFile.read() == nil)
    }

    @Test func pidFileClearedWhenTheChildExitsOnItsOwn() async {
        let h = makeHost(spawner: FakeAutoSpawner { _ in FakeAutoProcess(processIdentifier: 55) }, sleep: { _ in
            // Backoff never ends, so the exited child isn't replaced.
            try await Task.sleep(for: .seconds(3600))
        })
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)
        #expect(h.pidFile.read()?.pid == 55)

        h.spawner.processes[0].exit(1)
        await waitForState(h.host, .starting)
        #expect(h.pidFile.read() == nil)
        h.host.setEnabled(false)
    }

    /// The first spawn waits for the launch's orphan reap, so the host can't start a second engine
    /// beside one an earlier Waxwane left running, whatever order startup runs in.
    @Test func firstSpawnWaitsForTheOrphanReap() async {
        let reaps = Occurrences()
        let reapFinished = Occurrences()
        let h = makeHost(reapOrphans: {
            reaps.record()
            await reapFinished.wait(for: 1)
        })
        h.host.setEnabled(true)
        await reaps.wait(for: 1)
        await yieldToHost()
        #expect(h.spawner.commands.isEmpty)

        reapFinished.record()
        await h.spawner.spawns.wait(for: 1)
        h.host.restart()
        await h.spawner.spawns.wait(for: 2)
        #expect(reaps.count == 1)
        h.host.setEnabled(false)
    }

    /// An orphaned `cswap auto` keeps switching whether or not this launch ever spawns, so launch reaps
    /// it with auto-switch off or blocked too. The reap still runs only once.
    @Test func prepareForLaunchReapsWhileOffOrBlockedAndOnlyOnce() async {
        let reaps = Occurrences()
        let h = makeHost(reapOrphans: { reaps.record() })
        h.host.setBlocked("Checking claude-swap…")

        await h.host.prepareForLaunch()
        #expect(reaps.count == 1)
        #expect(h.spawner.commands.isEmpty)

        h.host.setEnabled(true)
        h.host.setBlocked(nil)
        await h.spawner.spawns.wait(for: 1)
        await h.host.prepareForLaunch()
        #expect(reaps.count == 1)
        h.host.setEnabled(false)
    }

    /// On quit the host waits briefly for the child to exit, then removes its record.
    @Test func shutDownForTerminationRemovesTheRecordOnceTheChildHasExited() async {
        let h = makeHost()
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)
        #expect(h.pidFile.read()?.pid == 1000)

        h.host.shutDownForTermination(waitingUpTo: 5)
        #expect(h.spawner.processes[0].terminated)
        #expect(h.host.state == .off)
        #expect(h.pidFile.read() == nil)
    }

    /// A child halted earlier, say by a block, that is still exiting at quit is waited for too.
    @Test func shutDownForTerminationWaitsForAChildStillExitingFromAHalt() async {
        let h = makeHost(spawner: FakeAutoSpawner { _ in FakeAutoProcess(exitsOnTerminate: false, processIdentifier: 77) })
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)
        h.host.setBlocked("claude-swap menu bar is running")
        #expect(h.pidFile.read()?.pid == 77)

        // The child finishes exiting while the host waits on the main actor.
        let child = h.spawner.processes[0]
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { child.exit(FakeAutoProcess.terminatedStatus) }
        h.host.shutDownForTermination(waitingUpTo: 5)
        #expect(h.pidFile.read() == nil)
    }

    /// A halted child is forgotten once its exit has been seen, so the host doesn't keep it.
    @Test func haltedChildIsForgottenOnceItHasExited() async {
        let h = makeHost(spawner: FakeAutoSpawner { _ in FakeAutoProcess(exitsOnTerminate: false, processIdentifier: 77) })
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)
        h.host.setEnabled(false)
        #expect(h.host.remembersAHaltedChild)

        h.spawner.processes[0].exit(FakeAutoProcess.terminatedStatus)
        await h.host.waitForRetiredSupervisors()
        #expect(!h.host.remembersAHaltedChild)
    }

    /// A child that doesn't exit in time keeps its record, for the next launch to deal with.
    @Test func shutDownForTerminationKeepsTheRecordOfAChildStillRunning() async {
        let h = makeHost(spawner: FakeAutoSpawner { _ in FakeAutoProcess(exitsOnTerminate: false, processIdentifier: 77) })
        h.host.setEnabled(true)
        await h.spawner.spawns.wait(for: 1)

        h.host.shutDownForTermination(waitingUpTo: 0.1)
        #expect(h.pidFile.read()?.pid == 77)
        h.spawner.processes[0].exit(FakeAutoProcess.terminatedStatus)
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
        await h.host.waitForRetiredSupervisors()
        #expect(h.spawner.commands.count == 1)
        #expect(h.sleeper.durations.isEmpty)
        #expect(h.host.state == .off)
    }
}
