import Foundation

/// The limits `LimitWatcher` has announced as reached and not yet seen reset.
public struct LimitAlertLog: Codable, Sendable, Equatable {
    public struct Reached: Codable, Sendable, Equatable {
        public var agent: Agent
        /// When the limit period announced resets, if known. It tells that period from the next one.
        public var resetsAt: Date?
    }

    /// Keyed by `key(_:_:)`.
    public var reached: [String: Reached]

    public init(reached: [String: Reached] = [:]) {
        self.reached = reached
    }

    /// An account's window. The email is part of it, because an account id names a Codex home, which
    /// can be signed in to another login.
    static func key(_ account: Account, _ kind: WindowKind) -> String {
        let window = switch kind {
        case .fiveHour: "fiveHour"
        case .weekly: "weekly"
        case .scoped(let name): "scoped:\(name)"
        }
        return "\(account.id.rawValue)|\(account.email?.lowercased() ?? "")|\(window)"
    }
}

/// Keeps the `LimitAlertLog` between launches, so a relaunch doesn't announce a limit again.
public struct LimitAlertStore: Sendable {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// An empty log when the file is missing or can't be read.
    public func load() -> LimitAlertLog {
        AtomicJSONFile.removeLeftoverTempFiles(for: url)
        return AtomicJSONFile.read(LimitAlertLog.self, from: url) ?? LimitAlertLog()
    }

    /// Best-effort: a failed write leaves the previous file untouched.
    public func save(_ log: LimitAlertLog) {
        try? AtomicJSONFile.write(log, to: url)
    }
}

/// Notifies when an account uses up its 5-hour or weekly limit, and again when that limit resets.
///
/// Each limit period is announced once: the reset time tells one period from the next. Only live
/// readings count, since a session log or a failed read may be out of date, and disabled accounts
/// are left out. Accounts `isWatched` turns down, such as Claude accounts while claude-swap's own
/// auto-switch engine is running and notifying, are left out and their limits forgotten.
@MainActor
public final class LimitWatcher {
    public private(set) var log: LimitAlertLog

    private let save: (LimitAlertLog) -> Void
    private let notifier: any Notifying
    private let isWatched: @MainActor (Account) -> Bool
    private let formatter: UsageFormatter
    private let now: () -> Date

    /// The windows watched, in the order their notifications are posted.
    static let watchedWindows: [WindowKind] = [.fiveHour, .weekly]
    /// Reset times this close together belong to the same limit period. The shortest limit lasts five
    /// hours, while a reading's reset time can shift by a little between reads.
    static let samePeriodTolerance: TimeInterval = 3600

    public init(
        log: LimitAlertLog,
        save: @escaping (LimitAlertLog) -> Void,
        notifier: any Notifying,
        isWatched: @escaping @MainActor (Account) -> Bool,
        formatter: UsageFormatter,
        now: @escaping () -> Date = Date.init
    ) {
        self.log = log
        self.save = save
        self.notifier = notifier
        self.isWatched = isWatched
        self.formatter = formatter
        self.now = now
    }

    /// Compares a live read of `agent`'s accounts with the limits already announced, and posts what
    /// changed. The log is updated before anything is posted, so reads handled one after another never
    /// announce the same change twice.
    public func accountsRead(_ accounts: [Account], of agent: Agent) async {
        var log = self.log
        var notes: [(title: String, body: String)] = []
        var present: Set<String> = []
        let now = now()

        for account in accounts where account.agent == agent && !account.isDisabled && isWatched(account) {
            for kind in Self.watchedWindows {
                let key = LimitAlertLog.key(account, kind)
                present.insert(key)
                guard account.status == .ok, let window = account.window(kind), let used = window.usedPercent
                else { continue }
                let earlier = log.reached[key]
                if used >= 100 {
                    if let earlier, Self.samePeriod(earlier.resetsAt, window.resetsAt) { continue }
                    log.reached[key] = .init(agent: agent, resetsAt: window.resetsAt)
                    notes.append(reachedNote(account, kind, resetsAt: window.resetsAt, now: now))
                } else if earlier != nil {
                    log.reached[key] = nil
                    notes.append(resetNote(account, kind))
                }
            }
        }
        // Removed, disabled and unwatched accounts start afresh if they come back.
        for (key, reached) in log.reached where reached.agent == agent && !present.contains(key) {
            log.reached[key] = nil
        }

        if log != self.log {
            self.log = log
            save(log)
        }
        for note in notes {
            await notifier.post(title: note.title, body: note.body)
        }
    }

    private static func samePeriod(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return true }
        return abs(a.timeIntervalSince(b)) < samePeriodTolerance
    }

    private static func name(_ kind: WindowKind) -> String {
        switch kind {
        case .fiveHour: "5-hour"
        case .weekly: "weekly"
        case .scoped(let name): name
        }
    }

    private func reachedNote(
        _ account: Account, _ kind: WindowKind, resetsAt: Date?, now: Date
    ) -> (title: String, body: String) {
        var body = "\(account.displayName) has used all of its \(Self.name(kind)) limit."
        if let resetsAt, resetsAt > now {
            var when = formatter.absolute(resetsAt, now: now)
            // "Today at 2:30 PM" reads as "It resets today at 2:30 PM"; a weekday stays as it is.
            if when.hasPrefix("Today") || when.hasPrefix("Tomorrow") {
                when = when.prefix(1).lowercased() + when.dropFirst()
            }
            body += " It resets \(when)."
        }
        return ("\(account.agent.shortName) limit reached", body)
    }

    private func resetNote(_ account: Account, _ kind: WindowKind) -> (title: String, body: String) {
        (
            "\(account.agent.shortName) limit reset",
            "\(account.displayName)’s \(Self.name(kind)) limit has reset, so it’s ready to use again."
        )
    }
}
