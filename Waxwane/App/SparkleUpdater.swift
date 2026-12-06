import AppKit
import Sparkle
import WaxwaneKit

/// Checks for newer Waxwane releases with Sparkle and reports them through `status`.
///
/// Waxwane lives in the menu bar, so a background check doesn't pop Sparkle's window over whatever the
/// user is doing: it sets `status.availableVersion`, which shows the footer badge and the Settings row
/// (Sparkle's "gentle reminders"). Clicking either opens Sparkle's window, which asks before installing.
@MainActor
final class SparkleUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private(set) var status: AppUpdateStatus!
    private var controller: SPUStandardUpdaterController!
    private var canCheckObservation: NSKeyValueObservation?
    private var automaticChecksObservation: NSKeyValueObservation?

    /// Release builds check for updates. Debug builds would offer to replace themselves with the
    /// release, so they only do when launched with `-WaxwaneEnableUpdates YES`.
    static var isEnabled: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WaxwaneEnableUpdates")
        #else
        true
        #endif
    }

    override init() {
        super.init()
        let enabled = Self.isEnabled
        // Started below, once `status` exists for the delegate methods to update.
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        let updater = controller.updater
        status = AppUpdateStatus(
            isEnabled: enabled,
            automaticallyChecks: updater.automaticallyChecksForUpdates,
            check: {
                // Waxwane has no Dock icon, so Sparkle's window would open behind other apps.
                NSApp.activate()
                updater.checkForUpdates()
            },
            setAutomaticallyChecks: { updater.automaticallyChecksForUpdates = $0 })
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateBusy() }
        }
        automaticChecksObservation = updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateAutomaticChecks() }
        }
        if enabled {
            controller.startUpdater()
        }
    }

    private func updateAutomaticChecks() {
        let on = controller.updater.automaticallyChecksForUpdates
        if status.automaticallyChecks != on {
            status.updaterChangedAutomaticChecks(on)
        }
    }

    private func updateBusy() {
        status.isBusy = status.isEnabled && !controller.updater.canCheckForUpdates
    }

    // MARK: SPUUpdaterDelegate

    /// `-WaxwaneUpdateFeedURL <url>` points the updater at another appcast, for testing an update
    /// locally. An update from it must still be signed with the key built into the app.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        UserDefaults.standard.string(forKey: "WaxwaneUpdateFeedURL")
    }

    // MARK: SPUStandardUserDriverDelegate

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// A background check always leaves the update to the badge, even right after launch, when Sparkle
    /// would otherwise call it "immediate focus" and open its window. Waxwane starts at login and has no
    /// Dock icon, so that window would open unasked, often behind other apps. A check the user starts
    /// isn't a scheduled one and still shows Sparkle's window straight away.
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    /// Sparkle calls its user driver delegate on the main thread.
    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        // When Sparkle shows its own window, the user is already looking at the update.
        guard !handleShowingUpdate else { return }
        let version = update.displayVersionString
        MainActor.assumeIsolated { status.availableVersion = version }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { status.availableVersion = nil }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { status.availableVersion = nil }
    }
}
