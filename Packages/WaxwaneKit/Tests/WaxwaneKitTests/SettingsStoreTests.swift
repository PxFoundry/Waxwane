import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct SettingsStoreTests {
    /// Removes each test's directories when the test ends.
    private let temporary = TemporaryDirectories("waxwane-store")

    private func makeStore() -> SettingsStore {
        SettingsStore(url: temporary.path().appending(path: "settings.json"))
    }

    @Test func updateMutatesOnlyTheGivenFieldsAndPersists() async throws {
        let store = makeStore()
        var initial = WaxwaneSettings()
        initial.refreshInterval = .thirty
        try await store.save(initial)

        let returned = try await store.update { $0.latestClaudeSwapVersion = "1.3.0" }
        #expect(returned.latestClaudeSwapVersion == "1.3.0")
        #expect(returned.refreshInterval == .thirty)
        let loaded = await store.load()
        #expect(loaded == returned)
    }

    @Test func updateStartsFromDefaultsWhenNothingIsStored() async throws {
        let returned = try await makeStore().update { $0.autoSwitchEnabled = true }
        #expect(returned == { var s = WaxwaneSettings(); s.autoSwitchEnabled = true; return s }())
    }

    @Test func loadSynchronouslyReadsWhatWasSaved() async throws {
        let store = makeStore()
        #expect(store.loadSynchronously() == WaxwaneSettings())
        var saved = WaxwaneSettings()
        saved.menuBarMode = .perAgent
        saved.hasCompletedFirstLaunch = true
        try await store.save(saved)
        #expect(store.loadSynchronously() == saved)
    }
}
