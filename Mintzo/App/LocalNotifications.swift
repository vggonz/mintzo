import MintzoCore
import UserNotifications

/// Notifications for messages: local ones while the app is running, and the alerts the push server sends otherwise.
@MainActor
final class LocalNotifications: NSObject, UNUserNotificationCenterDelegate {
    /// Opens a conversation. A tap that arrives before anyone listens (a cold start from the alert) waits for it.
    var onOpenChat: (@MainActor (String) -> Void)? {
        didSet { deliverPendingTap() }
    }
    private let center = UNUserNotificationCenter.current()
    private var pendingTap: (jid: String, at: Date)?
    private var isInstalled = false

    /// Becomes the notification delegate. iOS wants this done before the app finishes launching, or the tap that
    /// launched it is lost.
    func install() {
        guard !isInstalled else { return }
        isInstalled = true
        center.delegate = self
        // The notification extension tags rich alerts with this category: it supplies the text shown when previews are
        // hidden on the lock screen and the "N more messages" line a conversation's stack ends with.
        let category = UNNotificationCategory(
            identifier: NotificationKeys.category, actions: [], intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: String(localized: "New message"),
            categorySummaryFormat: NSLocalizedString("%u more messages from %@", comment: "Notification stack summary"),
            options: [])
        center.setNotificationCategories([category])
    }

    func activate() {
        install()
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

    /// Alerts for messages a background refresh found in the archive, worded as the notification extension words them,
    /// and the icon badge. Returns once iOS has them all, so a process about to be suspended does not drop any.
    func announce(_ plans: [NotificationPlan], badge: Int?) async {
        for plan in plans {
            let content = UNMutableNotificationContent()
            NoticePlans.apply(plan, to: content)
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
        if let badge { try? await center.setBadgeCount(badge) }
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

    // These are the completion-handler forms on purpose. The `async` forms hand the completion back to UIKit from a
    // background thread, and UIKit answers with "Call must be made on main thread": every tap on an alert crashed the app.

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // A push that reaches an open app (the server counted us as away for a moment) says nothing the chat doesn't.
        let options: UNNotificationPresentationOptions =
            notification.request.trigger is UNPushNotificationTrigger ? [] : [.banner, .list, .sound]
        nonisolated(unsafe) let finish = completionHandler
        Self.onMain { finish(options) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // Push alerts carry no conversation: opening one just opens the app, which then catches up.
        let jid = response.notification.request.content.userInfo[NotificationKeys.jid] as? String
        nonisolated(unsafe) let finish = completionHandler
        Self.onMain { [self] in
            // A tap brings the app to the foreground, but the window is not active yet (that is when the database is
            // picked up again), and opening the chat needs it now.
            MintzoDatabase.resumeAll()
            if let jid { open(jid) }
            finish()
        }
    }

    private func open(_ jid: String) {
        if let onOpenChat {
            onOpenChat(jid)
        } else {
            pendingTap = (jid, Date())
        }
    }

    private func deliverPendingTap() {
        guard let onOpenChat else {
            pendingTap = nil
            return
        }
        guard let tap = pendingTap else { return }
        pendingTap = nil
        // An old tap must not open a chat after a sign-in that happened long afterwards.
        if Date().timeIntervalSince(tap.at) < 60 { onOpenChat(tap.jid) }
    }

    /// UIKit calls the delegate on the main thread; this makes sure the answer goes back there either way.
    private nonisolated static func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            Task { @MainActor in body() }
        }
    }
}
