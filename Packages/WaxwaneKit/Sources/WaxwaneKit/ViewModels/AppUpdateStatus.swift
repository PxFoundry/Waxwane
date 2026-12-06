import Foundation
import Observation

/// Whether a newer Waxwane is out, for the footer badge and the Settings "Waxwane" section.
///
/// The app's updater sets `availableVersion` and `isBusy`; the actions go back to it through the
/// closures. Installing always goes through the updater's own window, which asks first.
@MainActor @Observable
public final class AppUpdateStatus {
    /// False in debug builds unless they're launched with `-WaxwaneEnableUpdates YES`.
    public let isEnabled: Bool
    /// The newer version found by a background check, until the user has seen it.
    public var availableVersion: String?
    /// A check or an install is under way.
    public var isBusy = false
    public private(set) var automaticallyChecks: Bool

    @ObservationIgnored private let check: @MainActor () -> Void
    @ObservationIgnored private let applyAutomaticallyChecks: @MainActor (Bool) -> Void

    public init(
        isEnabled: Bool,
        automaticallyChecks: Bool,
        check: @escaping @MainActor () -> Void,
        setAutomaticallyChecks: @escaping @MainActor (Bool) -> Void
    ) {
        self.isEnabled = isEnabled
        self.automaticallyChecks = automaticallyChecks
        self.check = check
        self.applyAutomaticallyChecks = setAutomaticallyChecks
    }

    public var canCheck: Bool { isEnabled && !isBusy }

    public var badgeText: String? {
        isEnabled && availableVersion != nil ? "Waxwane Update Available" : nil
    }

    public var updateText: String? {
        guard isEnabled, let availableVersion else { return nil }
        return "Waxwane Update Available (\(availableVersion))"
    }

    public var disabledNote: String? {
        isEnabled ? nil : "Updates are off in debug builds."
    }

    /// Checks now, which shows the updater's window: the found update, or that Waxwane is up to date.
    public func checkForUpdates() {
        guard canCheck else { return }
        check()
    }

    public func setAutomaticallyChecks(_ on: Bool) {
        guard isEnabled else { return }
        automaticallyChecks = on
        applyAutomaticallyChecks(on)
    }

    /// The updater changed the setting itself, so the toggle shows the new value.
    public func updaterChangedAutomaticChecks(_ on: Bool) {
        automaticallyChecks = on
    }
}
