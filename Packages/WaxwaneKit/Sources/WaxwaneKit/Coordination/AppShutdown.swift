import Foundation

/// What Waxwane does as it quits.
@MainActor
public enum AppShutdown {
    /// Stops polling, cancels a Codex sign-in in progress, then stops auto-switch.
    ///
    /// `AutoSwitchHost` has no deinit, so without this its `cswap auto` would outlive Waxwane. Stopping
    /// it blocks for up to `timeout` while the child exits, so the sign-in is cancelled first: its
    /// `codex login` gets SIGTERM straight away and can exit within that wait.
    public static func shutDown(
        coordinator: UsageCoordinator,
        addAccount: AddAccountViewModel,
        autoSwitch: AutoSwitchHost,
        waitingUpTo timeout: TimeInterval
    ) {
        coordinator.stop()
        addAccount.cancelSignIn()
        // Waits briefly for `cswap auto` to exit, so its pidfile record goes with it.
        autoSwitch.shutDownForTermination(waitingUpTo: timeout)
    }
}
