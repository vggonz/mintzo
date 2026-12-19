import UserNotifications

/// Notifications for messages: local ones while the app is running, and the alerts the push server sends otherwise.
@MainActor
final class LocalNotifications: NSObject, UNUserNotificationCenterDelegate {
    var onOpenChat: (@MainActor (String) -> Void)?
    private let center = UNUserNotificationCenter.current()

    func activate() {
        center.delegate = self
        // The notification extension tags rich alerts with this category: it supplies the text shown when previews are
        // hidden on the lock screen and the "N more messages" line a conversation's stack ends with.
        let category = UNNotificationCategory(
            identifier: NotificationKeys.category, actions: [], intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: String(localized: "New message"),
            categorySummaryFormat: NSLocalizedString("%u more messages from %@", comment: "Notification stack summary"),
            options: [])
        center.setNotificationCategories([category])
        Task { _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound]) }
    }

    func post(title: String, body: String, jid: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = jid
        content.categoryIdentifier = NotificationKeys.category
        content.userInfo = [NotificationKeys.jid: jid]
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

    /// Removes the generic alerts the push server sent while the app was closed. The ones the notification extension
    /// rewrote name their conversation and stay until that conversation is opened.
    func clearRemote() {
        Task {
            let ids = await center.deliveredNotifications()
                .filter {
                    $0.request.trigger is UNPushNotificationTrigger
                        && $0.request.content.userInfo[NotificationKeys.jid] == nil
                }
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
        // A push that reaches an open app (the server counted us as away for a moment) says nothing the chat doesn't.
        notification.request.trigger is UNPushNotificationTrigger ? [] : [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        // Push alerts carry no conversation: opening one just opens the app, which then catches up.
        guard let jid = response.notification.request.content.userInfo[NotificationKeys.jid] as? String else { return }
        await MainActor.run { onOpenChat?(jid) }
    }
}
