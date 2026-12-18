import UserNotifications

/// Local notifications for messages that arrive while the app is running.
/// Background delivery needs push, which needs a paid Apple developer account.
@MainActor
final class LocalNotifications: NSObject, UNUserNotificationCenterDelegate {
    var onOpenChat: (@MainActor (String) -> Void)?
    private let center = UNUserNotificationCenter.current()

    func activate() {
        center.delegate = self
        Task { _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound]) }
    }

    func post(title: String, body: String, jid: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = jid
        content.userInfo = ["jid": jid]
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Removes what is still on the lock screen or in the notification center for a conversation the user has just opened.
    func clear(jid: String) {
        Task {
            let ids = await center.deliveredNotifications()
                .filter { $0.request.content.threadIdentifier == jid }
                .map(\.request.identifier)
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    func setBadge(_ count: Int) {
        Task { try? await center.setBadgeCount(count) }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard let jid = response.notification.request.content.userInfo["jid"] as? String else { return }
        await MainActor.run { onOpenChat?(jid) }
    }
}
