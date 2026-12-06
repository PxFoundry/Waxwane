import Foundation
import UserNotifications
import WaxwaneKit

/// Posts auto-switch and limit notifications while the Notifications setting is on. Permission is
/// asked for on the first post, not at launch.
actor UserNotifier: Notifying {
    private let isEnabled: @MainActor @Sendable () -> Bool
    private var hasRequestedAuthorization = false

    init(isEnabled: @escaping @MainActor @Sendable () -> Bool) {
        self.isEnabled = isEnabled
    }

    func post(title: String, body: String) async {
        guard await isEnabled() else { return }
        let center = UNUserNotificationCenter.current()
        if !hasRequestedAuthorization {
            hasRequestedAuthorization = true
            _ = try? await center.requestAuthorization(options: [.alert])
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // A denied permission makes this fail; there's nothing more to do then.
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
