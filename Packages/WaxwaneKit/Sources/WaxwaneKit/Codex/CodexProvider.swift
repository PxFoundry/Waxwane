import Foundation

/// Opens a connection to Codex for one home; nil means Codex's default `~/.codex`.
public typealias CodexConnector = @Sendable (_ codexHome: URL?) async throws -> any CodexRPC

/// Reads Codex usage for the main home and every extra home (spec §7.3).
public struct CodexProvider: UsageProvider {
    public var agent: Agent { .codex }

    private let store: CodexHomeStore
    private let connector: CodexConnector
    private let rollout: CodexRolloutReader
    private let gate: CodexAccessGate?

    public init(store: CodexHomeStore, connector: @escaping CodexConnector, rollout: CodexRolloutReader, gate: CodexAccessGate? = nil) {
        self.store = store
        self.connector = connector
        self.rollout = rollout
        self.gate = gate
    }

    private enum Outcome: Sendable {
        case read(account: CodexAccountRead.Account?, limits: CodexRateLimitsRead, fetchedAt: Date)
        /// The main home's newest limits from Codex's session logs, written at `modified`.
        case sessionLog(limits: CodexRateLimitsRead, modified: Date)
        /// Codex isn't installed, and for the main home there are no session logs either.
        case codexNotFound(String)
        case failed(String)
    }

    /// - Throws: `CancellationError` when the task is cancelled; a cancelled read says nothing about
    ///   Codex, so it isn't reported as a failure.
    public func accounts(detail: FetchDetail) async throws -> [Account] {
        try await gate?.acquire()
        do {
            try Task.checkCancellation()
            try await store.requireNoPendingSwitch()
            let result = try await readAccounts(detail: detail)
            await gate?.release()
            return result
        } catch {
            await gate?.release()
            throw error
        }
    }

    private func readAccounts(detail: FetchDetail) async throws -> [Account] {
        var homes = await store.homes()
        var outcomes = [Outcome?](repeating: nil, count: homes.count)
        try await withThrowingTaskGroup(of: (Int, Outcome).self) { group in
            for (index, home) in homes.enumerated() {
                group.addTask { (index, try await read(home, detail: detail)) }
            }
            for try await (index, outcome) in group { outcomes[index] = outcome }
        }
        // Reads that ignored the cancellation and finished anyway aren't current.
        try Task.checkCancellation()

        // Main's email from a live read, else from its last live read, for the duplicate flag.
        let mainEmail: String?
        if case .read(let account, _, _)? = outcomes.first {
            mainEmail = account?.email
            // Best effort: the store keeps it in memory when it can't be saved yet.
            await store.rememberMainEmail(mainEmail)
        } else {
            mainEmail = await store.rememberedMainEmail()
        }
        // A switch uses the stored emails, so keep the extras' up to date from live reads.
        for (index, home) in homes.enumerated() where !home.isMain {
            if case .read(let account, _, _)? = outcomes[index], let email = account?.email {
                await store.rememberExtraEmail(id: home.id, email: email)
                homes[index].email = email
            }
        }
        return zip(homes, outcomes).compactMap { home, outcome in
            switch outcome {
            case .read(let account, let limits, let fetchedAt)?:
                return Self.makeAccount(
                    home: home, account: account, limits: limits, mainEmail: mainEmail, fetchedAt: fetchedAt)
            case .sessionLog(let limits, let modified)?:
                var fromLog = Self.makeAccount(
                    home: home, account: nil, limits: limits, mainEmail: nil, fetchedAt: modified)
                fromLog.status = .sessionLog
                return fromLog
            case .codexNotFound(let message)?:
                // Without Codex or its session logs there is nothing to read for Main, so it isn't
                // shown as failing. An extra home was added with Codex, so it says why it can't be read.
                return home.isMain ? nil : Self.failedAccount(home: home, message: message)
            case .failed(let message)?:
                return Self.failedAccount(home: home, message: message)
            case nil:
                return Self.failedAccount(home: home, message: "no result")
            }
        }
    }

    public static func makeAccount(
        home: CodexHome,
        account: CodexAccountRead.Account?,
        limits: CodexRateLimitsRead?,
        mainEmail: String?,
        fetchedAt: Date
    ) -> Account {
        let email = account?.email
        // An extra home that reports no account is compared by the email stored when it was added.
        let comparedEmail = email ?? home.email
        let isDuplicate = !home.isMain && comparedEmail != nil && mainEmail != nil
            && comparedEmail?.lowercased() == mainEmail?.lowercased()
        let plan = limits?.rateLimits.planType ?? account?.planType
        let credits = limits?.rateLimitResetCredits.map { credits in
            ResetCredits(
                availableCount: credits.availableCount,
                credits: (credits.credits ?? []).map { credit in
                    ResetCredit(
                        id: credit.id, title: credit.title,
                        expiresAt: credit.expiresAt.map { Date(timeIntervalSince1970: TimeInterval($0)) })
                })
        }
        return Account(
            id: home.isMain ? .codexMain : .codex(homeID: home.id),
            agent: .codex,
            displayName: displayName(home: home, account: account),
            email: email,
            isActive: home.isMain,
            canSwitch: !home.isMain && UUID(uuidString: home.id) != nil && email != nil && home.email != nil
                && !isDuplicate,
            status: isDuplicate ? .duplicateOfMain : .ok,
            windows: [limits?.rateLimits.primary, limits?.rateLimits.secondary].compactMap { $0.map(window) },
            resetCredits: credits,
            planLabel: plan.map { $0.prefix(1).uppercased() + $0.dropFirst() },
            fetchedAt: fetchedAt)
    }

    // MARK: Private

    /// Rethrows only cancellation; every other failure is an outcome.
    private func read(_ home: CodexHome, detail: FetchDetail) async throws -> Outcome {
        let directory = await store.directory(for: home)
        do {
            let client = try await connector(directory)
            do {
                let account: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
                let limits: CodexRateLimitsRead = try await client.call(
                    "account/rateLimits/read",
                    params: CodexRateLimitsParams(excludeResetCreditDetails: detail == .background))
                await client.close()
                return .read(account: account.account, limits: limits, fetchedAt: Date())
            } catch {
                await client.close()
                throw error
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if home.isMain, let (limits, modified) = try? rollout.latest() {
                return .sessionLog(limits: limits, modified: modified)
            }
            if case .executableNotFound? = error as? WaxwaneError { return .codexNotFound(userMessage(for: error)) }
            return .failed(userMessage(for: error))
        }
    }

    private static func failedAccount(home: CodexHome, message: String) -> Account {
        Account(
            id: home.isMain ? .codexMain : .codex(homeID: home.id),
            agent: .codex,
            displayName: displayName(home: home, account: nil),
            isActive: home.isMain,
            status: .fetchFailed(message: message))
    }

    private static func displayName(home: CodexHome, account: CodexAccountRead.Account?) -> String {
        if let name = home.displayName { return name }
        if home.isMain { return "Main" }
        if let workspace = account?.workspaceName { return workspace }
        if let email = account?.email { return String(email.prefix { $0 != "@" }) }
        return "Codex"
    }

    private static func window(_ window: CodexRateLimitsRead.Window) -> UsageWindow {
        let kind: WindowKind =
            switch window.windowDurationMins {
            case 300?: .fiveHour
            case 10080?: .weekly
            case let minutes? where minutes >= 1440 && minutes % 1440 == 0: .scoped(name: "\(minutes / 1440)d")
            case let minutes? where minutes >= 60 && minutes % 60 == 0: .scoped(name: "\(minutes / 60)h")
            case let minutes?: .scoped(name: "\(minutes)m")
            case nil: .scoped(name: "?")
            }
        return UsageWindow(
            kind: kind,
            usedPercent: Double(window.usedPercent),
            resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) })
    }
}
