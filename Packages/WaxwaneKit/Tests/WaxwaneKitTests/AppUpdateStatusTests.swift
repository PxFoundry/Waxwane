import Foundation
import Testing
@testable import WaxwaneKit

/// Records the actions an `AppUpdateStatus` sends to the updater.
@MainActor private final class UpdaterCalls {
    var checks = 0
    var toggles: [Bool] = []
}

@MainActor
@Suite struct AppUpdateStatusTests {
    private func status(
        enabled: Bool = true, automaticallyChecks: Bool = true, calls: UpdaterCalls = UpdaterCalls()
    ) -> AppUpdateStatus {
        AppUpdateStatus(
            isEnabled: enabled, automaticallyChecks: automaticallyChecks,
            check: { calls.checks += 1 },
            setAutomaticallyChecks: { calls.toggles.append($0) })
    }

    @Test func badgeAndTextFollowTheAvailableVersion() {
        let s = status()
        #expect(s.badgeText == nil)
        #expect(s.updateText == nil)
        s.availableVersion = "0.2.0"
        #expect(s.badgeText == "Waxwane Update Available")
        #expect(s.updateText == "Waxwane Update Available (0.2.0)")
        #expect(s.disabledNote == nil)
    }

    @Test func disabledShowsTheNoteAndNoBadge() {
        let s = status(enabled: false)
        s.availableVersion = "0.2.0"
        #expect(s.badgeText == nil)
        #expect(s.updateText == nil)
        #expect(s.disabledNote == "Updates are off in debug builds.")
        #expect(!s.canCheck)
    }

    /// A badge clicked on a debug build, or while Sparkle is already busy, does nothing.
    @Test func checkIsIgnoredWhenDisabledOrBusy() {
        let disabledCalls = UpdaterCalls()
        status(enabled: false, calls: disabledCalls).checkForUpdates()
        #expect(disabledCalls.checks == 0)

        let calls = UpdaterCalls()
        let s = status(calls: calls)
        s.isBusy = true
        #expect(!s.canCheck)
        s.checkForUpdates()
        #expect(calls.checks == 0)
        s.isBusy = false
        #expect(s.canCheck)
        s.checkForUpdates()
        #expect(calls.checks == 1)
    }

    @Test func automaticChecksToggle() {
        let calls = UpdaterCalls()
        let s = status(calls: calls)
        s.setAutomaticallyChecks(false)
        #expect(s.automaticallyChecks == false)
        #expect(calls.toggles == [false])

        let disabledCalls = UpdaterCalls()
        let disabled = status(enabled: false, automaticallyChecks: true, calls: disabledCalls)
        disabled.setAutomaticallyChecks(false)
        #expect(disabled.automaticallyChecks == true)
        #expect(disabledCalls.toggles.isEmpty)
    }

    /// When the updater changes the setting itself, the toggle follows without sending it back.
    @Test func automaticChecksFollowTheUpdater() {
        let calls = UpdaterCalls()
        let s = status(automaticallyChecks: true, calls: calls)
        s.updaterChangedAutomaticChecks(false)
        #expect(s.automaticallyChecks == false)
        s.updaterChangedAutomaticChecks(true)
        #expect(s.automaticallyChecks == true)
        #expect(calls.toggles.isEmpty)
    }
}
