import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct MenuBarPresentationTests {
    let now = Date(timeIntervalSince1970: 1_796_472_960)

    func claude(five: Double? = 38, weekly: Double? = 62, active: Bool = true, fiveReset: Date? = nil) -> Account {
        var w: [UsageWindow] = []
        if let five { w.append(UsageWindow(kind: .fiveHour, usedPercent: five, resetsAt: fiveReset)) }
        if let weekly { w.append(UsageWindow(kind: .weekly, usedPercent: weekly)) }
        return Account(id: .claude(number: 1, email: "a@b.c"), agent: .claudeCode, displayName: "A",
                       isActive: active, windows: w)
    }

    func codex(five: Double? = 29, weekly: Double? = 48) -> Account {
        var w: [UsageWindow] = []
        if let five { w.append(UsageWindow(kind: .fiveHour, usedPercent: five)) }
        if let weekly { w.append(UsageWindow(kind: .weekly, usedPercent: weekly)) }
        return Account(id: .codexMain, agent: .codex, displayName: "Codex", windows: w)
    }

    func make(_ accounts: [Account], mode: MenuBarMode = .activeClaude, numbers: MenuBarNumbers = .both,
              display: DisplayMode = .used, attention: Bool = false) -> MenuBarPresentation {
        MenuBarPresentation.make(accounts: accounts, mode: mode, numbers: numbers, display: display,
                                 attention: attention, now: now)
    }

    /// A free Codex plan reports only a 30-day window; it's shown rather than nothing.
    func freeCodex(used: Double = 12) -> Account {
        Account(id: .codexMain, agent: .codex, displayName: "Codex",
                windows: [UsageWindow(kind: .scoped(name: "30d"), usedPercent: used)])
    }

    @Test func perAgentShowsAFreeCodexPlansOnlyWindow() {
        let p = make([claude(), freeCodex()], mode: .perAgent)
        #expect(p.text == "\(Agent.claudeCode.glyph) 38% · 62%   \(Agent.codex.glyph) 12%")
        #expect(p.glyphFraction == 0.38)
        #expect(make([claude(), freeCodex()], mode: .perAgent, numbers: .fiveHour).text.hasSuffix("\(Agent.codex.glyph) 12%"))
    }

    @Test func activeModeFallsBackToAFreeCodexPlansWindow() {
        let p = make([freeCodex()])
        #expect(p.text == "12% 30d used")
        #expect(p.glyphFraction == 0.12)
        #expect(make([freeCodex()], display: .remaining).text == "88% 30d left")
    }

    @Test func modeABoth() {
        let p = make([claude(), codex()])
        #expect(p.text == "38% used · 62% weekly")
        #expect(p.glyphFraction == 0.38)
    }

    @Test func modeAFiveHourOnly() {
        #expect(make([claude()], numbers: .fiveHour).text == "38% used")
    }

    @Test func modeAWeeklyOnly() {
        #expect(make([claude()], numbers: .weekly).text == "62% weekly")
    }

    @Test func modeARemaining() {
        #expect(make([claude()], display: .remaining).text == "62% left · 38% weekly left")
        #expect(make([claude()], numbers: .fiveHour, display: .remaining).text == "62% left")
        #expect(make([claude()], numbers: .weekly, display: .remaining).text == "38% weekly left")
    }

    @Test func modeAFallsBackToCodex() {
        let p = make([codex()])
        #expect(p.text == "29% used · 48% weekly")
        #expect(p.glyphFraction == 0.29)
    }

    @Test func modeANoActiveClaudeFallsBackToCodex() {
        #expect(make([claude(active: false), codex()]).text == "29% used · 48% weekly")
    }

    @Test func modeAMissingWindowShowsKnownPart() {
        #expect(make([claude(weekly: nil)]).text == "38% used")
        #expect(make([claude(five: nil)]).text == "62% weekly")
    }

    /// Spec §8.1 "No data at all: glyph only": an active Claude account with no windows shows no text,
    /// and never borrows the Codex account's numbers.
    @Test func modeAActiveClaudeWithoutWindowsShowsNoText() {
        var bare = claude()
        bare.windows = []
        let p = make([bare, codex()])
        #expect(p.text == "")
        #expect(p.glyphFraction == nil)
    }

    @Test func modeBBoth() {
        #expect(make([claude(), codex()], mode: .perAgent).text == "✳ 38% · 62%   ◈ 29% · 48%")
    }

    @Test func modeBClaudeOnly() {
        #expect(make([claude()], mode: .perAgent).text == "✳ 38% · 62%")
    }

    @Test func modeBSingleNumberAndRemaining() {
        #expect(make([claude()], mode: .perAgent, numbers: .fiveHour).text == "✳ 38%")
        #expect(make([claude(), codex()], mode: .perAgent, display: .remaining).text == "✳ 62% · 38%   ◈ 71% · 52%")
        #expect(make([claude(weekly: nil)], mode: .perAgent).text == "✳ 38%")
    }

    @Test func modeBOmitsSegmentWithoutWindows() {
        #expect(make([claude(five: nil, weekly: nil), codex()], mode: .perAgent).text == "◈ 29% · 48%")
        #expect(make([claude(five: nil, weekly: nil)], mode: .perAgent).text == "")
    }

    @Test func glyphFractionClamped() {
        #expect(make([claude(five: 130)]).glyphFraction == 1.0)
    }

    @Test func glyphFractionIgnoresDisplayMode() {
        #expect(make([claude()], display: .remaining).glyphFraction == 0.38)
    }

    @Test func glyphFractionNilWhenUnknown() {
        #expect(make([claude(five: nil)]).glyphFraction == nil)
    }

    @Test func emptyWhenNoAccounts() {
        let p = make([])
        #expect(p.text == "")
        #expect(p.glyphFraction == nil)
        #expect(make([], mode: .perAgent).text == "")
    }

    @Test func attentionPassesThrough() {
        #expect(make([claude()], attention: true).attention)
        #expect(!make([claude()], attention: false).attention)
    }

    @Test func usesEffectiveWindow() {
        let p = make([claude(fiveReset: now.addingTimeInterval(-60))])
        #expect(p.text == "0% used · 62% weekly")
        #expect(p.glyphFraction == 0)
    }
}
