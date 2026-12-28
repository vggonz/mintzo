import Foundation
import MintzoCore
import MintzoXMPP
import UserNotifications

/// How what a catch-up found in the archive is announced. Compiled into the app (background refresh) and into the
/// notification extension, so both word an alert the same way.
enum NoticePlans {
    /// One alert for each of `notices` (oldest first), leaving out the conversations the user has muted and the kinds
    /// of alert switched off, for the conversation if it chose its own and in Settings (`kinds`) if not. A reaction
    /// that is alerted is also noted on its conversation, which is what puts it on the icon badge until it is read.
    static func make(
        from notices: [IncomingNotice], store: MintzoCore.ChatStore, accountId: Int64, showsPreview: Bool,
        kinds: NotificationKinds
    ) async -> [NotificationPlan] {
        var titles: [String: String] = [:]
        var plans: [NotificationPlan] = []
        for notice in notices {
            let jid = notice.conversationJid
            let settings = (try? await store.alertSettings(accountId: accountId, jid: jid)) ?? ConversationAlertSettings()
            if settings.isMuted || !notice.isAllowed(by: settings.effectiveKinds(global: kinds)) { continue }
            if !notice.reactedEmojis.isEmpty {
                try? await store.noteUnseenReaction(accountId: accountId, conversationJid: jid)
            }
            if titles[jid] == nil {
                titles[jid] = (try? await store.notificationTitle(accountId: accountId, jid: jid)) ?? jid
            }
            plans.append(
                NotificationPlan(
                    conversationJid: jid, title: titles[jid] ?? jid, senderNick: notice.senderNick,
                    body: notice.notificationBody(showsPreview: showsPreview)))
        }
        return plans
    }

    /// Fills in an alert: who wrote it, what, under which conversation (see the category the app registers).
    static func apply(_ plan: NotificationPlan, to content: UNMutableNotificationContent) {
        content.title = plan.title
        content.body = PreviewText.notificationText(for: plan.body, senderNick: plan.senderNick)
        content.threadIdentifier = plan.threadIdentifier
        content.categoryIdentifier = NotificationKeys.category
        // Completes the stack's "N more messages from …" line.
        content.summaryArgument = plan.title
        var info = content.userInfo
        info[NotificationKeys.jid] = plan.conversationJid
        content.userInfo = info
    }
}
