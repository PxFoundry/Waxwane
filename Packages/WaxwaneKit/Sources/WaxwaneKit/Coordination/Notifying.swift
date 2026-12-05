/// Shows the user a notification.
public protocol Notifying: Sendable {
    func post(title: String, body: String) async
}
