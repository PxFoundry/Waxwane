import Foundation
import Observation

/// Sample data mirroring `designs/waxwane-orbit.svg`, for the preview window and SwiftUI previews.
public enum PreviewFixtures {
    /// Every date is relative to `now`, so countdowns read as in the design at any moment.
    public static func snapshot(now: Date) -> Snapshot {
        func at(days: Double = 0, hours: Double = 0, minutes: Double = 0) -> Date {
            now.addingTimeInterval(((days * 24 + hours) * 60 + minutes) * 60)
        }

        let personal = Account(
            id: .claude(number: 1, email: "personal@example.com"),
            agent: .claudeCode,
            displayName: "Personal",
            alias: "Personal",
            email: "personal@example.com",
            claudeNumber: 1,
            isActive: true,
            canSwitch: true,
            windows: [
                UsageWindow(kind: .fiveHour, usedPercent: 38, resetsAt: at(hours: 2, minutes: 14)),
                UsageWindow(kind: .weekly, usedPercent: 62, resetsAt: at(days: 3, hours: 6)),
            ],
            planLabel: "Max",
            fetchedAt: now)

        let work = Account(
            id: .claude(number: 2, email: "work@example.com"),
            agent: .claudeCode,
            displayName: "Work",
            alias: "Work",
            email: "work@example.com",
            claudeNumber: 2,
            canSwitch: true,
            windows: [
                UsageWindow(kind: .fiveHour, usedPercent: 16, resetsAt: at(hours: 1, minutes: 42)),
                UsageWindow(kind: .weekly, usedPercent: 33, resetsAt: at(days: 5, hours: 2)),
            ],
            planLabel: "Max",
            fetchedAt: now)

        let codex = Account(
            id: .codexMain,
            agent: .codex,
            displayName: "Personal",
            email: "personal@example.com",
            windows: [
                UsageWindow(kind: .fiveHour, usedPercent: 29, resetsAt: at(hours: 4, minutes: 6)),
                UsageWindow(kind: .weekly, usedPercent: 48, resetsAt: at(days: 4, hours: 11)),
            ],
            resetCredits: ResetCredits(
                availableCount: 1,
                credits: [ResetCredit(id: "preview-credit", title: "Usage reset", expiresAt: at(days: 7))]),
            planLabel: "Plus",
            fetchedAt: now)

        return Snapshot(accounts: [personal, work, codex], takenAt: now)
    }

    /// An Orbit view model over `snapshot(now:)`, for the preview window and SwiftUI previews.
    ///
    /// It never runs cswap or codex: the providers return the fixture accounts, nothing is cached,
    /// there are no Claude account actions, and auto-switch stays off. Display-mode changes are
    /// kept in memory. The accounts appear once the initial refresh finishes, a moment after this returns.
    @MainActor public static func orbitViewModel(now: Date) -> OrbitViewModel {
        makeOrbitViewModel(now: now).model
    }

    /// `orbitViewModel(now:)`, returned once the accounts are loaded.
    @MainActor public static func loadedOrbitViewModel(now: Date) async -> OrbitViewModel {
        let (model, loading) = makeOrbitViewModel(now: now)
        await loading.value
        return model
    }

    /// The preview view model plus its initial refresh.
    @MainActor static func makeOrbitViewModel(now: Date) -> (model: OrbitViewModel, loading: Task<Void, Never>) {
        let accounts = snapshot(now: now).accounts
        let coordinator = UsageCoordinator(
            providers: Agent.allCases.map { agent in
                FixtureProvider(agent: agent, accounts: accounts.filter { $0.agent == agent })
            },
            cache: NoSnapshotCache(),
            now: { now })
        // Never enabled, so it never spawns `cswap auto`.
        let autoSwitch = AutoSwitchHost(
            spawner: InertSpawner(), locator: InertLocator(), notifier: SilentNotifier(), onSwitch: {})
        let settings = PreviewSettings()
        let model = OrbitViewModel(
            coordinator: coordinator,
            actions: nil,
            autoSwitch: autoSwitch,
            settings: { settings.value },
            updateSettings: { $0(&settings.value) },
            claudeSwapState: { .installed(version: "1.0.0") },
            updateAvailable: { nil },
            now: { now })
        let loading = Task { await coordinator.refresh(detail: .background) }
        return (model, loading)
    }
}

// MARK: - Inert dependencies for the preview view model

private struct FixtureProvider: UsageProvider {
    let agent: Agent
    let accounts: [Account]

    func accounts(detail: FetchDetail) async throws -> [Account] { accounts }
}

private struct NoSnapshotCache: SnapshotCaching {
    func load() async -> Snapshot? { nil }
    func save(_ s: Snapshot) async {}
}

private struct InertSpawner: ProcessSpawning {
    func spawn(_ command: Command) throws -> any SpawnedProcess {
        throw WaxwaneError.commandFailed(command: command.executable.lastPathComponent, message: "Previews never run commands")
    }
}

private struct InertLocator: ExecutableLocating {
    var childEnvironment: [String: String] { [:] }
    func locate(_ tool: Tool) async -> URL? { nil }
    func invalidate() async {}
}

private struct SilentNotifier: Notifying {
    func post(title: String, body: String) async {}
}

/// Observable so a display-mode toggle redraws the preview.
@MainActor @Observable
private final class PreviewSettings {
    var value = WaxwaneSettings()
}
