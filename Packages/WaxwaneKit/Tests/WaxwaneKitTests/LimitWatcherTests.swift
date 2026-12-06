import Foundation
import Testing
@testable import WaxwaneKit

@MainActor
@Suite(.timeLimit(.minutes(1))) struct LimitWatcherTests {
    private static let now = Date(timeIntervalSince1970: 1_796_472_960) // 2026-12-05T12:16:00Z
    private static let fiveHourReset = now.addingTimeInterval(2 * 3600 + 14 * 60) // Today at 2:30 PM
    private static let weeklyReset = Date(timeIntervalSince1970: 1_796_731_200) // Tue 12:00 PM (Dec 8)

    private let directories = TemporaryDirectories("waxwane-limits")

    private static let formatter: UsageFormatter = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return UsageFormatter(calendar: calendar, locale: Locale(identifier: "en_US"))
    }()

    private final class Saves {
        var logs: [LimitAlertLog] = []
    }

    private func makeWatcher(
        log: LimitAlertLog = LimitAlertLog(),
        notifier: RecordingNotifier,
        saves: Saves = Saves(),
        isWatched: @escaping @MainActor (Account) -> Bool = { _ in true }
    ) -> LimitWatcher {
        LimitWatcher(
            log: log, save: { saves.logs.append($0) }, notifier: notifier, isWatched: isWatched,
            formatter: Self.formatter, now: { Self.now })
    }

    private func codex(
        _ name: String = "work", fiveHour: Double? = 40, weekly: Double? = 20,
        email: String? = "work@example.com", status: AccountStatus = .ok, disabled: Bool = false
    ) -> Account {
        Account(
            id: .codex(homeID: name), agent: .codex, displayName: name, email: email,
            isDisabled: disabled, status: status,
            windows: [
                fiveHour.map { UsageWindow(kind: .fiveHour, usedPercent: $0, resetsAt: Self.fiveHourReset) },
                weekly.map { UsageWindow(kind: .weekly, usedPercent: $0, resetsAt: Self.weeklyReset) },
            ].compactMap { $0 })
    }

    private func claude(_ number: Int, fiveHour: Double) -> Account {
        Account(
            id: .claude(number: number, email: "c\(number)@example.com"), agent: .claudeCode,
            displayName: "c\(number)", email: "c\(number)@example.com", claudeNumber: number,
            windows: [UsageWindow(kind: .fiveHour, usedPercent: fiveHour, resetsAt: Self.fiveHourReset)])
    }

    private typealias Note = RecordingNotifier.Note

    // MARK: Reaching and resetting

    @Test func notifiesOnceWhenALimitIsReached() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)

        await watcher.accountsRead([codex(fiveHour: 80)], of: .codex)
        #expect(notifier.notes.isEmpty)

        await watcher.accountsRead([codex(fiveHour: 100)], of: .codex)
        await watcher.accountsRead([codex(fiveHour: 100)], of: .codex)
        #expect(notifier.notes == [
            Note(title: "Codex limit reached", body: "work has used all of its 5-hour limit. It resets today at 2:30 PM."),
        ])
    }

    @Test func notifiesWhenTheLimitResets() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)

        await watcher.accountsRead([codex(fiveHour: 100)], of: .codex)
        await watcher.accountsRead([codex(fiveHour: 0)], of: .codex)
        await watcher.accountsRead([codex(fiveHour: 3)], of: .codex)
        #expect(notifier.notes.map(\.title) == ["Codex limit reached", "Codex limit reset"])
        #expect(notifier.notes.last?.body == "work’s 5-hour limit has reset, so it’s ready to use again.")
    }

    @Test func aResetWithoutAReachedLimitSaysNothing() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)
        await watcher.accountsRead([codex(fiveHour: 99)], of: .codex)
        await watcher.accountsRead([codex(fiveHour: 0)], of: .codex)
        #expect(notifier.notes.isEmpty)
    }

    @Test func weeklyLimitNamesItsDay() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)
        await watcher.accountsRead([codex(weekly: 100)], of: .codex)
        #expect(notifier.notes == [
            Note(title: "Codex limit reached", body: "work has used all of its weekly limit. It resets Tue 12:00 PM."),
        ])
    }

    @Test func reachedWithoutAResetTimeLeavesItOut() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)
        var account = codex(fiveHour: nil, weekly: nil)
        account.windows = [UsageWindow(kind: .fiveHour, usedPercent: 100)]
        await watcher.accountsRead([account], of: .codex)
        #expect(notifier.notes == [Note(title: "Codex limit reached", body: "work has used all of its 5-hour limit.")])
    }

    @Test func eachWindowAndAccountIsTrackedOnItsOwn() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)
        await watcher.accountsRead([codex("a", fiveHour: 100), codex("b", fiveHour: 10)], of: .codex)
        await watcher.accountsRead([codex("a", fiveHour: 100, weekly: 100), codex("b", fiveHour: 100)], of: .codex)
        #expect(notifier.notes.map(\.body) == [
            "a has used all of its 5-hour limit. It resets today at 2:30 PM.",
            "a has used all of its weekly limit. It resets Tue 12:00 PM.",
            "b has used all of its 5-hour limit. It resets today at 2:30 PM.",
        ])
    }

    @Test func aNewLimitPeriodNotifiesAgain() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)
        await watcher.accountsRead([codex(fiveHour: 100)], of: .codex)
        // Never seen below the limit, but the next period has started and is used up too.
        var next = codex(fiveHour: 100)
        next.windows[0].resetsAt = Self.fiveHourReset.addingTimeInterval(5 * 3600)
        await watcher.accountsRead([next], of: .codex)
        #expect(notifier.notes.map(\.title) == ["Codex limit reached", "Codex limit reached"])
    }

    @Test func aResetTimeThatDriftsIsTheSamePeriod() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)
        await watcher.accountsRead([codex(fiveHour: 100)], of: .codex)
        var drifted = codex(fiveHour: 100)
        drifted.windows[0].resetsAt = Self.fiveHourReset.addingTimeInterval(1)
        await watcher.accountsRead([drifted], of: .codex)
        #expect(notifier.notes.count == 1)
    }

    // MARK: Which readings count

    @Test func unreliableReadingsChangeNothing() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)
        await watcher.accountsRead([codex(fiveHour: 100, status: .sessionLog)], of: .codex)
        await watcher.accountsRead([codex(fiveHour: 100, status: .fetchFailed(message: "x"))], of: .codex)
        #expect(notifier.notes.isEmpty)

        await watcher.accountsRead([codex(fiveHour: 100)], of: .codex)
        // A failed read keeps the reached limit, so the reset after it is still announced.
        await watcher.accountsRead([codex(fiveHour: 0, status: .fetchFailed(message: "x"))], of: .codex)
        await watcher.accountsRead([codex(fiveHour: 0)], of: .codex)
        #expect(notifier.notes.map(\.title) == ["Codex limit reached", "Codex limit reset"])
    }

    @Test func disabledAccountsAreLeftOut() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)
        await watcher.accountsRead([codex(fiveHour: 100, disabled: true)], of: .codex)
        #expect(notifier.notes.isEmpty)
    }

    @Test func unwatchedAccountsAreLeftOutAndForgotten() async {
        let notifier = RecordingNotifier()
        var autoSwitchRunning = false
        let watcher = makeWatcher(notifier: notifier, isWatched: { $0.agent == .codex || !autoSwitchRunning })

        await watcher.accountsRead([claude(1, fiveHour: 100)], of: .claudeCode)
        #expect(notifier.notes == [
            Note(title: "Claude limit reached", body: "c1 has used all of its 5-hour limit. It resets today at 2:30 PM."),
        ])

        // claude-swap's engine notifies while it runs, so Waxwane stays quiet and forgets the limit.
        autoSwitchRunning = true
        await watcher.accountsRead([claude(1, fiveHour: 0), claude(2, fiveHour: 100)], of: .claudeCode)
        #expect(notifier.notes.count == 1)
        #expect(watcher.log.reached.isEmpty)
    }

    @Test func removedAccountsAreForgotten() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)
        await watcher.accountsRead([codex("a", fiveHour: 100), codex("b", fiveHour: 100)], of: .codex)
        await watcher.accountsRead([claude(1, fiveHour: 100)], of: .claudeCode)
        await watcher.accountsRead([codex("b", fiveHour: 100)], of: .codex)
        #expect(Set(watcher.log.reached.keys) == [
            LimitAlertLog.key(codex("b"), .fiveHour), LimitAlertLog.key(claude(1, fiveHour: 0), .fiveHour),
        ])
    }

    @Test func aHomeSignedInToAnotherLoginStartsAfresh() async {
        let notifier = RecordingNotifier()
        let watcher = makeWatcher(notifier: notifier)
        await watcher.accountsRead([codex(fiveHour: 100, email: "one@example.com")], of: .codex)
        await watcher.accountsRead([codex(fiveHour: 100, email: "two@example.com")], of: .codex)
        #expect(notifier.notes.map(\.title) == ["Codex limit reached", "Codex limit reached"])
    }

    // MARK: Persistence

    @Test func savesOnlyWhenTheLogChanges() async {
        let notifier = RecordingNotifier()
        let saves = Saves()
        let watcher = makeWatcher(notifier: notifier, saves: saves)
        await watcher.accountsRead([codex(fiveHour: 50)], of: .codex)
        await watcher.accountsRead([codex(fiveHour: 100)], of: .codex)
        await watcher.accountsRead([codex(fiveHour: 100)], of: .codex)
        await watcher.accountsRead([codex(fiveHour: 0)], of: .codex)
        #expect(saves.logs.count == 2)
        #expect(saves.logs.first?.reached.count == 1)
        #expect(saves.logs.last == LimitAlertLog())
    }

    @Test func aRelaunchDoesNotRepeatALimit() async throws {
        let store = LimitAlertStore(url: try directories.make().appending(path: "limit-alerts.json"))
        let first = RecordingNotifier()
        let watcher = LimitWatcher(
            log: store.load(), save: store.save, notifier: first, isWatched: { _ in true },
            formatter: Self.formatter, now: { Self.now })
        await watcher.accountsRead([codex(fiveHour: 100)], of: .codex)
        #expect(first.notes.count == 1)

        let second = RecordingNotifier()
        let relaunched = LimitWatcher(
            log: store.load(), save: store.save, notifier: second, isWatched: { _ in true },
            formatter: Self.formatter, now: { Self.now })
        await relaunched.accountsRead([codex(fiveHour: 100)], of: .codex)
        #expect(second.notes.isEmpty)
        await relaunched.accountsRead([codex(fiveHour: 0)], of: .codex)
        #expect(second.notes.map(\.title) == ["Codex limit reset"])
    }

    @Test func aMissingOrDamagedStoreStartsEmpty() throws {
        let url = try directories.make().appending(path: "limit-alerts.json")
        #expect(LimitAlertStore(url: url).load() == LimitAlertLog())
        try Data("not json".utf8).write(to: url)
        #expect(LimitAlertStore(url: url).load() == LimitAlertLog())
    }
}
