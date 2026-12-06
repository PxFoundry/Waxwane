import Foundation

/// The Orbit panel's large card for the hero account.
public struct HeroCardModel: Equatable, Sendable {
    // Identity
    public var id: AccountID
    public var agent: Agent
    public var agentTitle: String
    public var glyph: String
    public var name: String
    /// The claude-swap alias, which renaming starts from; nil when none is set.
    public var alias: String?
    public var isActive: Bool
    public var isDisabled: Bool
    /// "Active" for the active account, shown after the name.
    public var activeTag: String?
    /// "Paused" for an account disabled for auto-switch, as on the account rows.
    public var pausedTag: String?

    /// Shown for a value there's no reading for.
    public static let missingValue = "—"

    // 5-hour window; `ringText` and `fiveHourCountdown` are `missingValue` when there's no reading.
    public var ringFraction: Double
    public var ringText: String
    public var ringCaption: String
    public var fiveHourCountdown: String
    public var fiveHourAbsolute: String?

    // Weekly window; `weeklyText` is `missingValue` when there's no reading.
    public var weeklyText: String
    public var weeklyFraction: Double
    public var weeklyCaption: String
    public var weeklyResetLine: String?

    // Extras
    public var creditsChip: String?
    /// Hover text for the credits chip, such as "Expires Dec 12"; nil when no expiry is known.
    public var creditsExpiry: String?
    public var extraUsageLine: String?
    public var scopedLines: [String]
    public var statusNote: String?

    public init(
        id: AccountID, agent: Agent, agentTitle: String, glyph: String, name: String, alias: String?,
        isActive: Bool, isDisabled: Bool, activeTag: String?, pausedTag: String?, ringFraction: Double,
        ringText: String, ringCaption: String, fiveHourCountdown: String, fiveHourAbsolute: String?,
        weeklyText: String, weeklyFraction: Double, weeklyCaption: String, weeklyResetLine: String?,
        creditsChip: String?, creditsExpiry: String?, extraUsageLine: String?, scopedLines: [String],
        statusNote: String?
    ) {
        self.id = id; self.agent = agent; self.agentTitle = agentTitle; self.glyph = glyph; self.name = name
        self.alias = alias; self.isActive = isActive; self.isDisabled = isDisabled; self.activeTag = activeTag
        self.pausedTag = pausedTag; self.ringFraction = ringFraction; self.ringText = ringText
        self.ringCaption = ringCaption; self.fiveHourCountdown = fiveHourCountdown
        self.fiveHourAbsolute = fiveHourAbsolute; self.weeklyText = weeklyText
        self.weeklyFraction = weeklyFraction; self.weeklyCaption = weeklyCaption
        self.weeklyResetLine = weeklyResetLine; self.creditsChip = creditsChip
        self.creditsExpiry = creditsExpiry; self.extraUsageLine = extraUsageLine
        self.scopedLines = scopedLines; self.statusNote = statusNote
    }

    public static func make(_ a: Account, display: DisplayMode, formatter: UsageFormatter, now: Date) -> HeroCardModel {
        let fiveHour = a.window(.fiveHour).map { EffectiveWindow.make($0, now: now) }
        let weekly = a.window(.weekly).map { EffectiveWindow.make($0, now: now) }

        func shown(_ w: EffectiveWindow?) -> Double? {
            w?.usedPercent.map { display.value($0) }
        }
        func fraction(_ w: EffectiveWindow?) -> Double {
            shown(w).map { min(max($0 / 100, 0), 1) } ?? 0
        }
        func futureReset(_ w: EffectiveWindow?) -> Date? {
            w?.resetsAt.flatMap { $0 > now ? $0 : nil }
        }

        let fiveHourCountdown: String =
            if fiveHour?.isAwaitingRefresh == true {
                "reset, refreshing…"
            } else {
                futureReset(fiveHour).flatMap { formatter.countdown(to: $0, now: now) } ?? missingValue
            }

        let weeklyResetLine = futureReset(weekly).flatMap { reset in
            formatter.countdown(to: reset, now: now).map {
                "Resets in \($0) · \(formatter.absolute(reset, now: now))"
            }
        }

        let scopedLines: [String] = a.windows.compactMap { window in
            guard case .scoped(let name) = window.kind else { return nil }
            let effective = EffectiveWindow.make(window, now: now)
            guard let value = shown(effective) else { return nil }
            var line = "\(name) \(formatter.percent(value))" + (display == .remaining ? " left" : "")
            if let countdown = futureReset(effective).flatMap({ formatter.countdown(to: $0, now: now) }) {
                line += " · resets in \(countdown)"
            }
            return line
        }

        let extraUsageLine = a.extraUsage.map { extra in
            var line = "Extra usage \(formatter.percent(extra.usedPercent))"
            if let limit = extra.limit {
                let style = FloatingPointFormatStyle<Double>.Currency(code: extra.currency, locale: formatter.locale)
                    .precision(.fractionLength(0...2))
                line += " of \(limit.formatted(style))"
            }
            return line
        }

        return HeroCardModel(
            id: a.id,
            agent: a.agent,
            agentTitle: a.agent.displayName,
            glyph: a.agent.glyph,
            name: a.displayName,
            alias: a.alias,
            isActive: a.isActive,
            isDisabled: a.isDisabled,
            activeTag: a.isActive ? "Active" : nil,
            pausedTag: a.isDisabled ? "Paused" : nil,
            ringFraction: fraction(fiveHour),
            ringText: shown(fiveHour).map(formatter.percent) ?? missingValue,
            ringCaption: display == .used ? "5h used" : "5h left",
            fiveHourCountdown: fiveHourCountdown,
            fiveHourAbsolute: futureReset(fiveHour).map { formatter.absolute($0, now: now) },
            weeklyText: shown(weekly).map(formatter.percent) ?? missingValue,
            weeklyFraction: fraction(weekly),
            weeklyCaption: display == .used ? "Weekly used" : "Weekly left",
            weeklyResetLine: weeklyResetLine,
            creditsChip: a.resetCredits?.chip,
            creditsExpiry: a.resetCredits?.expiryText(formatter: formatter, now: now),
            extraUsageLine: extraUsageLine,
            scopedLines: scopedLines,
            statusNote: a.statusNote(now: now))
    }
}
