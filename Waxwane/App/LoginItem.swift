import Foundation
import ServiceManagement
import WaxwaneKit

/// Start at login, through `SMAppService.mainApp`.
struct LoginItem: LoginItemControlling {
    var isAvailable: Bool { Self.isActive }

    var isEnabled: Bool {
        guard Self.isActive else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    var requiresApproval: Bool {
        guard Self.isActive else { return false }
        return SMAppService.mainApp.status == .requiresApproval
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func setEnabled(_ on: Bool) throws {
        guard Self.isActive else { return }
        if on {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    /// Debug builds leave the login item alone unless launched with `-WaxwaneEnableLoginItem YES`.
    /// Start at login defaults to on, so a first launch would otherwise register a DerivedData build
    /// as a login item on the developer's Mac.
    private static var isActive: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WaxwaneEnableLoginItem")
        #else
        true
        #endif
    }
}
