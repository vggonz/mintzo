import Foundation
import MintzoCore
import MintzoXMPP

// What the app tells the system about incoming messages and calls: local alerts, and the registration that lets the
// server wake this device through push.
extension AppModel {
    // MARK: Notifications

    /// Tells the session whether the server should wake this device for new messages (Settings → Notifications), and
    /// which muted groups it can leave out when it is able to.
    func applyPush() {
        session?.configurePush(
            RemotePush.shared.registration, mutedJids: PushFilter.mutedJids(in: conversations.map(\.conversation)))
    }

    /// The Settings switch changed: ask iOS for a token if one is needed, and update the registration.
    func pushSwitchChanged() {
        RemotePush.shared.registerIfWanted()
        applyPush()
    }

    func handleIncoming(_ notice: IncomingNotice) {
        let item = conversations.first { $0.conversation.jid == notice.conversationJid }
        if item?.conversation.isMuted() == true { return }
        let kinds = item?.conversation.notificationKinds ?? Preferences.notificationKinds
        if !notice.isAllowed(by: kinds) { return }
        if isAppActive, activeChatJid == notice.conversationJid { return }
        // A reaction is no unread message: it counts on the icon until the chat is read (see `unseenReactions`).
        if !notice.reactedEmojis.isEmpty {
            let store = store, accountId = accountId, jid = notice.conversationJid
            Task { try? await store.noteUnseenReaction(accountId: accountId, conversationJid: jid) }
        }
        // Without the extension dropping the server's alert, that alert is the one the user gets: a local one would be a second.
        if !isAppActive, session?.pushStatus == .active, !SharedSettings.extensionDropsPushAlerts { return }
        let title = item?.conversation.displayTitle
            ?? contacts.first { $0.jid == notice.conversationJid }?.displayName
            ?? notice.conversationJid
        let body = notice.notificationBody(showsPreview: Preferences.showsNotificationPreviews)
        notifications?.post(
            title: title, body: PreviewText.notificationText(for: body, senderNick: notice.senderNick),
            jid: notice.conversationJid)
    }

    func notifyMissedCall(_ record: CallRecord) {
        let body = record.media == .video ? String(localized: "Missed video call") : String(localized: "Missed call")
        notifications?.post(title: displayName(for: record.peerJid), body: body, jid: record.peerJid)
    }
}
