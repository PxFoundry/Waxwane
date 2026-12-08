import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct OrbitPresentationTests {
    /// 2026-12-05T13:16:00Z, the moment the design mock shows.
    let now = ISO8601DateFormatter().date(from: "2026-12-05T13:16:00Z")!

    var formatter: UsageFormatter {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return UsageFormatter(calendar: calendar, locale: Locale(identifier: "en_US"))
    }

    func claude(
        _ number: Int?, name: String = "Claude", active: Bool = false, disabled: Bool = false,
        canSwitch: Bool = true, windows: [UsageWindow] = []
    ) -> Account {
        Account(
            id: AccountID(rawValue: "claude:\(number.map(String.init) ?? "?"):\(name)"),
            agent: .claudeCode, displayName: name, claudeNumber: number, isActive: active,
            isDisabled: disabled, canSwitch: canSwitch, windows: windows)
    }

    func codex(_ id: AccountID, name: String = "Codex", canSwitch: Bool = false) -> Account {
        Account(id: id, agent: .codex, displayName: name, canSwitch: canSwitch)
    }

    func row(_ a: Account, display: DisplayMode = .used) -> AccountRowModel {
        AccountRowModel.make(a, display: display, formatter: formatter, now: now)
    }

    func hero(_ a: Account, display: DisplayMode = .used) -> HeroCardModel {
        HeroCardModel.make(a, display: display, formatter: formatter, now: now)
    }

    func minutes(_ m: Double) -> Date { now.addingTimeInterval(m * 60) }

    // MARK: Layout

    @Test func heroIsActiveClaude() {
        let first = claude(1, name: "One")
        let active = claude(2, name: "Two", active: true)
        let main = codex(.codexMain)
        let split = OrbitLayout.split([first, main, active])
        #expect(split.hero == active)
        #expect(split.others == [first, main])
    }

    @Test func heroFallsBackToCodexMain() {
        let inactive = claude(1)
        let extra = codex(.codex(homeID: "a"))
        let main = codex(.codexMain)
        let split = OrbitLayout.split([inactive, extra, main])
        #expect(split.hero == main)
        #expect(split.others == [inactive, extra])

        let noMain = OrbitLayout.split([extra, inactive])
        #expect(noMain.hero == extra)
        #expect(noMain.others == [inactive])

        let empty = OrbitLayout.split([])
        #expect(empty.hero == nil)
        #expect(empty.others.isEmpty)
    }

    @Test func othersOrder() {
        let extraA = codex(.codex(homeID: "a"), name: "A")
        let extraB = codex(.codex(homeID: "b"), name: "B")
        let main = codex(.codexMain)
        let three = claude(3, name: "Three")
        let two = claude(2, name: "Two")
        let active = claude(1, name: "One", active: true)
        let unnumbered = claude(nil, name: "Unnumbered")
        let split = OrbitLayout.split([extraA, three, main, unnumbered, active, two, extraB])
        #expect(split.hero == active)
        #expect(split.others == [two, three, unnumbered, main, extraA, extraB])
    }

    // MARK: Hero card

    @Test func heroMatchesDesign() throws {
        let snapshot = PreviewFixtures.snapshot(now: now)
        let personal = try #require(OrbitLayout.split(snapshot.accounts).hero)
        let h = hero(personal)
        #expect(h.id == .claude(number: 1, email: "personal@example.com"))
        #expect(h.agent == .claudeCode)
        #expect(!h.isDisabled)
        #expect(h.agentTitle == "Claude Code")
        #expect(h.glyph == "✳")
        #expect(h.name == "Personal")
        #expect(h.isActive)
        #expect(h.activeTag == "Active")
        #expect(h.pausedTag == nil)
        #expect(h.ringText == "38%")
        #expect(h.ringFraction == 0.38)
        #expect(h.ringCaption == "5h used")
        #expect(h.fiveHourCountdown == "2h 14m")
        #expect(h.fiveHourAbsolute == "Today at 3:30 PM")
        #expect(h.weeklyText == "62%")
        #expect(h.weeklyFraction == 0.62)
        #expect(h.weeklyCaption == "Weekly used")
        #expect(h.weeklyResetLine?.hasPrefix("Resets in ") == true)
        #expect(h.creditsChip == nil)
        #expect(h.extraUsageLine == nil)
        #expect(h.scopedLines.isEmpty)
        #expect(h.statusNote == nil)
    }

    @Test func heroRemainingMode() throws {
        let personal = try #require(OrbitLayout.split(PreviewFixtures.snapshot(now: now).accounts).hero)
        let h = hero(personal, display: .remaining)
        #expect(h.ringText == "62%")
        #expect(h.ringFraction == 0.62)
        #expect(h.ringCaption == "5h left")
        #expect(h.weeklyText == "38%")
        #expect(h.weeklyFraction == 0.38)
        #expect(h.weeklyCaption == "Weekly left")
    }

    @Test func heroCarriesIdentityForItsMenu() {
        let paused = hero(claude(3, active: true, disabled: true))
        #expect(paused.id == AccountID(rawValue: "claude:3:Claude"))
        #expect(paused.isDisabled)
        #expect(paused.activeTag == "Active")
        #expect(paused.pausedTag == "Paused")

        let main = hero(codex(.codexMain))
        #expect(main.agent == .codex)
        #expect(!main.isDisabled)
        #expect(main.activeTag == nil)
        #expect(main.pausedTag == nil)
    }

    @Test func heroWeeklyResetLine() {
        let a = claude(1, active: true, windows: [
            UsageWindow(kind: .weekly, usedPercent: 62, resetsAt: minutes(3 * 1440 + 6 * 60)),
        ])
        // Saturday 13:16 plus 3d 6h is Tuesday 19:16 UTC.
        #expect(hero(a).weeklyResetLine == "Resets in 3d 6h · Tue 7:16 PM")
    }

    @Test func heroAfterFiveHourResetPassed() {
        let a = claude(1, active: true, windows: [
            UsageWindow(kind: .fiveHour, usedPercent: 90, resetsAt: minutes(-5)),
        ])
        let h = hero(a)
        #expect(h.ringText == "0%")
        #expect(h.ringFraction == 0)
        #expect(h.fiveHourCountdown == "reset, refreshing…")
        #expect(h.fiveHourAbsolute == nil)
        #expect(h.weeklyText == "—")
        #expect(h.weeklyFraction == 0)
        #expect(h.weeklyResetLine == nil)
    }

    /// With no reading, the card shows "—" for the ring, the countdown and the weekly value.
    @Test func heroWithoutWindows() {
        let h = hero(claude(1, active: true))
        #expect(h.ringText == "—")
        #expect(h.ringFraction == 0)
        #expect(h.fiveHourCountdown == "—")
        #expect(h.fiveHourAbsolute == nil)
        #expect(h.weeklyText == "—")
        #expect(h.weeklyFraction == 0)
    }

    @Test func heroExtras() {
        var a = claude(1, active: true, windows: [
            UsageWindow(kind: .scoped(name: "Fable"), usedPercent: 12, resetsAt: minutes(2 * 1440 + 3 * 60)),
            UsageWindow(kind: .scoped(name: "Opus"), usedPercent: 40),
        ])
        a.resetCredits = ResetCredits(availableCount: 2)
        a.extraUsage = ExtraUsage(usedPercent: 12, used: 6, limit: 50, currency: "USD")
        a.status = .reloginRequired
        let h = hero(a)
        #expect(h.creditsChip == "2 resets available")
        #expect(h.extraUsageLine == "Extra usage 12% of $50")
        #expect(h.scopedLines == ["Fable 12% · resets in 2d 3h", "Opus 40%"])
        #expect(h.statusNote == "re-login needed")

        #expect(hero(a, display: .remaining).scopedLines == ["Fable 88% left · resets in 2d 3h", "Opus 60% left"])

        a.extraUsage = ExtraUsage(usedPercent: 30, used: 15, limit: nil, currency: "USD")
        #expect(hero(a).extraUsageLine == "Extra usage 30%")
    }

    // MARK: Rows

    @Test func rowMatchesDesign() throws {
        let others = OrbitLayout.split(PreviewFixtures.snapshot(now: now).accounts).others
        let work = row(try #require(others.first))
        #expect(work.title == "Claude · Work")
        #expect(work.glyph == "✳")
        #expect(work.usageLine == "5h 16% used · Weekly 33% used")
        #expect(work.usageSegments == [
            UsageSegment(label: "5h", value: "16% used"),
            UsageSegment(label: "Weekly", value: "33% used"),
        ])
        #expect(work.resetLine == "Next reset in 1h 42m")
        #expect(work.showsSwitch)
        #expect(work.creditsChip == nil)
        #expect(!work.isDimmed)
        #expect(work.pausedTag == nil)

        let codexRow = row(try #require(others.last))
        #expect(codexRow.title == "Codex · Personal")
        #expect(codexRow.glyph == "◈")
        #expect(codexRow.usageLine == "5h 29% used · Weekly 48% used")
        #expect(codexRow.resetLine == "Next reset in 4h 06m")
        #expect(codexRow.creditsChip == "1 reset available")
        #expect(!codexRow.showsSwitch)
    }

    @Test func rowRemainingAndMissingWindows() {
        let both = claude(2, windows: [
            UsageWindow(kind: .fiveHour, usedPercent: 16, resetsAt: minutes(102)),
            UsageWindow(kind: .weekly, usedPercent: 33, resetsAt: minutes(3000)),
        ])
        #expect(row(both, display: .remaining).usageLine == "5h 84% left · Weekly 67% left")
        #expect(row(both, display: .remaining).usageSegments == [
            UsageSegment(label: "5h", value: "84% left"),
            UsageSegment(label: "Weekly", value: "67% left"),
        ])

        let weeklyOnly = claude(2, windows: [UsageWindow(kind: .weekly, usedPercent: 33)])
        #expect(row(weeklyOnly).usageLine == "Weekly 33% used")
        #expect(row(weeklyOnly).usageSegments == [UsageSegment(label: "Weekly", value: "33% used")])
        #expect(row(weeklyOnly).resetLine == nil)

        #expect(row(claude(2)).usageLine == nil)
        #expect(row(claude(2)).usageSegments.isEmpty)
    }

    /// A free Codex plan has only a 30-day window; the row shows it in place of 5h and weekly.
    @Test func rowShowsOtherWindowsWithoutStandardOnes() {
        var free = codex(.codexMain)
        free.windows = [UsageWindow(kind: .scoped(name: "30d"), usedPercent: 0, resetsAt: minutes(43200))]
        #expect(row(free).usageSegments == [UsageSegment(label: "30d", value: "0% used")])
        #expect(row(free, display: .remaining).usageLine == "30d 100% left")
        #expect(row(free).resetLine?.hasPrefix("Next reset in ") == true)

        // With standard windows, other windows stay out of the row.
        let claudeWithModel = claude(2, windows: [
            UsageWindow(kind: .fiveHour, usedPercent: 16),
            UsageWindow(kind: .scoped(name: "Opus"), usedPercent: 50),
        ])
        #expect(row(claudeWithModel).usageLine == "5h 16% used")
    }

    @Test func rowResetLineSkipsPassedResets() {
        let a = claude(2, windows: [
            UsageWindow(kind: .fiveHour, usedPercent: 80, resetsAt: minutes(-10)),
            UsageWindow(kind: .weekly, usedPercent: 33, resetsAt: minutes(3000)),
        ])
        #expect(row(a).resetLine == "Next reset in 2d 2h")
        #expect(row(a).usageLine == "5h 0% used · Weekly 33% used")
    }

    @Test func switchableCodexRowShowsSwitch() {
        #expect(!row(codex(.codexMain)).showsSwitch)
        #expect(row(codex(.codex(homeID: "x"), canSwitch: true)).showsSwitch)
    }

    @Test func activeOrUnswitchableClaudeRowHidesSwitch() {
        #expect(!row(claude(1, active: true)).showsSwitch)
        #expect(!row(claude(1, canSwitch: false)).showsSwitch)
    }

    @Test func disabledRowPausedNoSwitch() {
        let r = row(claude(2, disabled: true))
        #expect(!r.showsSwitch)
        #expect(r.isDimmed)
        #expect(r.pausedTag == "Paused")
    }

    @Test func longNamesTruncate() {
        let alias = String(repeating: "a", count: 40)
        let title = row(claude(2, name: alias)).title
        #expect(title.count <= "Claude · ".count + 24)
        #expect(title.hasSuffix("…"))
        #expect(title == "Claude · " + String(repeating: "a", count: 23) + "…")

        let exactly24 = String(repeating: "b", count: 24)
        #expect(row(claude(2, name: exactly24)).title == "Claude · " + exactly24)
    }

    @Test func creditsChipPluralises() {
        var a = claude(2)
        #expect(row(a).creditsChip == nil)
        a.resetCredits = ResetCredits(availableCount: 0)
        #expect(row(a).creditsChip == nil)
        a.resetCredits = ResetCredits(availableCount: 1)
        #expect(row(a).creditsChip == "1 reset available")
        a.resetCredits = ResetCredits(availableCount: 2)
        #expect(row(a).creditsChip == "2 resets available")
    }

    @Test func creditsExpiry() {
        var a = claude(1, active: true)
        #expect(hero(a).creditsExpiry == nil)
        a.resetCredits = ResetCredits(availableCount: 1)
        #expect(hero(a).creditsExpiry == nil)
        a.resetCredits = ResetCredits(availableCount: 1, credits: [
            ResetCredit(id: "a", expiresAt: ISO8601DateFormatter().date(from: "2026-12-12T00:00:00Z"))])
        #expect(hero(a).creditsExpiry == "Expires Dec 12")
        #expect(row(a).creditsExpiry == "Expires Dec 12")
        a.resetCredits = ResetCredits(availableCount: 2, credits: [
            ResetCredit(id: "late", expiresAt: ISO8601DateFormatter().date(from: "2026-12-20T00:00:00Z")),
            ResetCredit(id: "none"),
            ResetCredit(id: "gone", expiresAt: ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")),
            ResetCredit(id: "soon", expiresAt: ISO8601DateFormatter().date(from: "2026-12-12T00:00:00Z"))])
        #expect(hero(a).creditsExpiry == "Earliest expires Dec 12")
        #expect(row(a).creditsExpiry == "Earliest expires Dec 12")
        a.resetCredits = ResetCredits(availableCount: 0, credits: [
            ResetCredit(id: "a", expiresAt: ISO8601DateFormatter().date(from: "2026-12-12T00:00:00Z"))])
        #expect(hero(a).creditsExpiry == nil)
    }

    @Test func modelsCanBeBuiltOutsideThePackage() {
        let r = AccountRowModel(
            id: .codexMain, glyph: "◈", title: "Codex · Main", usageLine: nil, usageSegments: [], resetLine: nil,
            creditsChip: nil, creditsExpiry: nil, statusNote: nil, showsSwitch: false, isDimmed: false, pausedTag: nil)
        #expect(r.title == "Codex · Main")
        let h = HeroCardModel(
            id: .codexMain, agent: .codex, agentTitle: "Codex", glyph: "◈", name: "Main", alias: nil,
            isActive: false, isDisabled: false, activeTag: nil, pausedTag: nil, ringFraction: 0, ringText: "—",
            ringCaption: "5h used", fiveHourCountdown: "—", fiveHourAbsolute: nil, weeklyText: "—",
            weeklyFraction: 0, weeklyCaption: "Weekly used", weeklyResetLine: nil, creditsChip: nil,
            creditsExpiry: nil, extraUsageLine: nil, scopedLines: [], statusNote: nil)
        #expect(h.name == "Main")
    }

    @Test func rowStatusNote() {
        var a = claude(2)
        #expect(row(a).statusNote == nil)
        a.status = .reloginRequired
        #expect(row(a).statusNote == "re-login needed")
    }

    // MARK: Status line

    struct StatusCase: Sendable, CustomTestStringConvertible {
        var autoSwitch: AutoSwitchHost.State
        var claudeSwap: ClaudeSwapInstallState?
        var claudeError: WaxwaneError?
        var expected: StatusLine?
        var testDescription: String { "\(autoSwitch) \(String(describing: claudeSwap)) \(String(describing: claudeError))" }
    }

    static let setUpMissing = StatusLine(
        text: "claude-swap not installed — Set up", action: .setUpClaudeSwap, isAttention: false)
    static let setUpBroken = StatusLine(
        text: "claude-swap isn't working — Set up", action: .setUpClaudeSwap, isAttention: false)
    static let unsupported = StatusLine(text: "claude-swap version not supported", action: nil, isAttention: false)
    static let stopped = StatusLine(
        text: "⚠ Auto-switch stopped — Restart", action: .restartAutoSwitch, isAttention: true)
    static let blocked = StatusLine(
        text: "Auto-switch waiting: turn off claude-swap's menu bar", action: .openSettings, isAttention: false)
    static let running = StatusLine(text: "Auto-switch running", action: nil, isAttention: false)
    static let checking = StatusLine(text: "Checking claude-swap…", action: nil, isAttention: false)
    static let unchecked = StatusLine(
        text: "Auto-switch waiting: couldn't check claude-swap's menu bar", action: .openSettings, isAttention: false)

    static let installed = ClaudeSwapInstallState.installed(version: "1.2.0")

    static let statusCases: [StatusCase] = [
        StatusCase(autoSwitch: .stopped(reason: "x"), claudeSwap: .missing(uvAvailable: true),
                   claudeError: .unsupportedSchema(2), expected: setUpMissing),
        StatusCase(autoSwitch: .running, claudeSwap: .missing(uvAvailable: false), expected: setUpMissing),
        StatusCase(autoSwitch: .stopped(reason: "x"), claudeSwap: .broken(message: "boom"),
                   claudeError: .unsupportedSchema(2), expected: setUpBroken),
        StatusCase(autoSwitch: .stopped(reason: "x"), claudeSwap: installed,
                   claudeError: .unsupportedSchema(2), expected: unsupported),
        StatusCase(autoSwitch: .running, claudeSwap: nil, claudeError: .unsupportedSchema(3), expected: unsupported),
        StatusCase(autoSwitch: .stopped(reason: "x"), claudeSwap: installed,
                   claudeError: .timeout, expected: stopped),
        StatusCase(autoSwitch: .blocked(reason: "legacy menu bar running"), claudeSwap: installed, expected: blocked),
        StatusCase(autoSwitch: .blocked(reason: AutoSwitchBlockReason.checking), claudeSwap: nil, expected: checking),
        StatusCase(autoSwitch: .blocked(reason: AutoSwitchBlockReason.unchecked), claudeSwap: installed,
                   expected: unchecked),
        StatusCase(autoSwitch: .blocked(reason: AutoSwitchBlockReason.legacyRunning), claudeSwap: installed,
                   expected: blocked),
        StatusCase(autoSwitch: .running, claudeSwap: installed, expected: running),
        StatusCase(autoSwitch: .starting, claudeSwap: installed, expected: nil),
        StatusCase(autoSwitch: .off, claudeSwap: installed, expected: nil),
        // A failing Claude read is shown, rather than left to the account rows, which never show it.
        StatusCase(autoSwitch: .off, claudeSwap: nil,
                   claudeError: .commandFailed(command: "cswap list", message: "x"), expected: claudeReadFailed("x")),
        StatusCase(autoSwitch: .running, claudeSwap: installed, claudeError: .timeout,
                   expected: claudeReadFailed("Timed out")),
        StatusCase(autoSwitch: .blocked(reason: AutoSwitchBlockReason.legacyRunning), claudeSwap: installed,
                   claudeError: .timeout, expected: claudeReadFailed("Timed out")),
    ]

    static func claudeReadFailed(_ message: String) -> StatusLine {
        StatusLine(text: "Couldn't read Claude usage — \(message)", action: nil, isAttention: true)
    }

    @Test(arguments: statusCases)
    func statusLinePriority(_ c: StatusCase) {
        #expect(StatusLine.make(autoSwitch: c.autoSwitch, claudeSwap: c.claudeSwap, claudeError: c.claudeError)
            == c.expected)
    }

    // MARK: Footer

    func footer(
        _ age: TimeInterval?, cached: Bool = false, interval: RefreshInterval = .sixty,
        display: DisplayMode = .used, update: String? = nil
    ) -> FooterModel {
        FooterModel.make(
            updatedAt: age.map { now.addingTimeInterval(-$0) }, isCached: cached,
            savedAt: cached ? age.map { now.addingTimeInterval(-$0) } : nil, interval: interval,
            display: display, updateAvailable: update, appUpdateBadge: nil, now: now)
    }

    @Test func ageTextUnits() {
        #expect(AgeText.ago(30) == "just now")
        #expect(AgeText.ago(5 * 60) == "5m ago")
        #expect(AgeText.ago(3 * 3600) == "3h ago")
        #expect(AgeText.ago(3 * 86400 + 100) == "3d ago")
    }

    @Test func footerShowsTheWaxwaneBadge() {
        let shown = FooterModel.make(
            updatedAt: now, isCached: false, savedAt: nil, interval: .sixty, display: .used,
            updateAvailable: nil, appUpdateBadge: "Waxwane Update Available", now: now)
        #expect(shown.appUpdateBadge == "Waxwane Update Available")
        #expect(footer(0).appUpdateBadge == nil)
    }

    @Test func footerStaleness() {
        #expect(footer(0).updatedText == "Updated just now")
        #expect(footer(59).updatedText == "Updated just now")
        #expect(footer(5 * 60).updatedText == "Updated 5m ago")
        #expect(!footer(5 * 60).isStale)

        // 60 s interval: the threshold is max(3 min, 15 min) = 15 min.
        #expect(footer(15 * 60).updatedText == "Updated 15m ago")
        #expect(!footer(15 * 60).isStale)
        #expect(footer(16 * 60).updatedText == "Updated 16m ago · stale")
        #expect(footer(16 * 60).isStale)
        #expect(footer(2 * 3600).updatedText == "Updated 2h ago · stale")

        // 5 min interval: the threshold is max(15 min, 15 min) = 15 min.
        #expect(footer(14 * 60, interval: .fiveMinutes).updatedText == "Updated 14m ago")
        #expect(footer(16 * 60, interval: .fiveMinutes).isStale)

        // Never live.
        #expect(footer(nil, cached: true).updatedText == "Showing saved data")
        #expect(!footer(nil, cached: true).isStale)
        #expect(footer(nil).updatedText == "")
        #expect(!footer(nil).isStale)
    }

    /// Saved data says how old it is, and goes stale like a live reading.
    @Test func footerForSavedData() {
        #expect(footer(30, cached: true).updatedText == "Showing saved data")
        #expect(!footer(30, cached: true).isStale)
        #expect(footer(5 * 60, cached: true).updatedText == "Saved data from 5m ago")
        #expect(!footer(5 * 60, cached: true).isStale)
        #expect(footer(2 * 3600, cached: true).updatedText == "Saved data from 2h ago")
        #expect(footer(2 * 3600, cached: true).isStale)
    }

    /// A live agent's age is never worded as the age of saved data.
    @Test func footerForSavedDataWithoutASavedAge() {
        let live = now.addingTimeInterval(-10 * 60)
        let m = FooterModel.make(
            updatedAt: live, isCached: true, savedAt: nil, interval: .sixty, display: .used,
            updateAvailable: nil, appUpdateBadge: nil, now: now)
        #expect(m.updatedText == "Showing saved data")
        let older = FooterModel.make(
            updatedAt: live, isCached: true, savedAt: now.addingTimeInterval(-2 * 3600), interval: .sixty,
            display: .used, updateAvailable: nil, appUpdateBadge: nil, now: now)
        #expect(older.updatedText == "Saved data from 2h ago")
    }

    @Test func heroCarriesTheAlias() {
        var a = claude(1, name: "personal", active: true)
        #expect(hero(a).alias == nil)
        a.alias = "Personal"
        a.displayName = "Personal"
        #expect(hero(a).alias == "Personal")
    }

    @Test func sessionLogNoteShowsItsAge() {
        var a = codex(.codexMain, name: "Main")
        a.status = .sessionLog
        a.fetchedAt = now.addingTimeInterval(-3 * 3600)
        #expect(row(a).statusNote == "from Codex session log · 3h ago")
        #expect(hero(a).statusNote == "from Codex session log · 3h ago")
        a.fetchedAt = nil
        #expect(row(a).statusNote == "from Codex session log")
    }

    @Test func footerLabels() {
        #expect(footer(0).displayLabel == "Display: Used")
        #expect(footer(0, display: .remaining).displayLabel == "Display: Remaining")
        #expect(footer(0).updateBadge == nil)
        #expect(footer(0, update: "1.3.0").updateBadge == "cswap Update Available")
    }
}
