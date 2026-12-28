import Foundation
import GRDB

/// What a notification says about a message, before it is put into the user's language (that happens at the edges,
/// so each target uses its own strings).
public enum NotificationBody: Sendable, Equatable {
    /// The text of the message, as far as it is worth showing.
    case text(String)
    /// A file, with no caption.
    case attachment(AttachmentKind)
    case location
    /// Encrypted content that could not be read.
    case unreadable
    /// The user keeps previews off: only the fact that something arrived.
    case hidden
    /// A call is ringing and could not be handed to the phone's call screen, so it is only announced.
    case incomingCall(CallMediaKind)
    /// Someone reacted to a message of ours; `to` says which one (as the text of an alert about it would).
    indirect case reaction(emojis: [String], to: NotificationBody)
    /// A reaction, with the previews off: only the fact that it happened.
    case hiddenReaction

    /// The longest text shown; the system cuts it further to fit.
    public static let maxTextLength = 400
    /// The longest part of the message reacted to that an alert quotes.
    public static let maxQuoteLength = 100

    public init(text: String, isUnreadable: Bool, attachmentKind: AttachmentKind?, showsPreview: Bool) {
        guard showsPreview else {
            self = .hidden
            return
        }
        if isUnreadable {
            self = .unreadable
        } else if GeoURI.parse(body: text) != nil {
            self = .location
        } else if text.isEmpty {
            // Nothing readable to show (a message made only of an unsupported element).
            if let attachmentKind { self = .attachment(attachmentKind) } else { self = .hidden }
        } else {
            // The quote a reply carries says nothing new in a one-line alert, and styling marks would only be noise.
            self = .text(String(MessageText.summary(text).prefix(Self.maxTextLength)))
        }
    }

    /// An alert about `emojis` somebody put on the message of ours with this text (or file).
    public init(reactions emojis: [String], toText text: String, attachmentKind: AttachmentKind?, showsPreview: Bool) {
        guard showsPreview else {
            self = .hiddenReaction
            return
        }
        var target = NotificationBody(text: text, isUnreadable: false, attachmentKind: attachmentKind, showsPreview: true)
        if case .text(let value) = target { target = .text(String(value.prefix(Self.maxQuoteLength))) }
        self = .reaction(emojis: emojis, to: target)
    }
}

/// One alert about a message, ready to be shown.
public struct NotificationPlan: Sendable, Equatable {
    public var conversationJid: String
    public var title: String
    /// Who wrote it, for messages in a room.
    public var senderNick: String?
    public var body: NotificationBody

    public init(conversationJid: String, title: String, senderNick: String? = nil, body: NotificationBody) {
        self.conversationJid = conversationJid
        self.title = title
        self.senderNick = senderNick
        self.body = body
    }

    /// Alerts of one conversation are shown together under this.
    public var threadIdentifier: String { conversationJid }
}

/// What the notification extension does with a push once it has looked at the archive.
public enum PushDecision: Sendable, Equatable {
    /// Show `latest` instead of the generic alert; `earlier` are the other new messages, oldest first.
    case show(latest: NotificationPlan, earlier: [NotificationPlan], badge: Int)
    /// There is nothing to tell the user: everything was read, muted or already known. Needs the filtering entitlement.
    case suppress(badge: Int)
    /// Leave the alert as the server worded it.
    case generic(badge: Int?)
}

public enum PushPlanner {
    /// More than this many earlier alerts at once are only noise; the newest ones are kept.
    public static let maxEarlier = 5

    /// - Parameters:
    ///   - news: alerts for the messages found new, oldest first (muted conversations left out).
    ///   - found: whether the catch-up came across anything that explains the push, before the mute filter: a message
    ///     it stored (muted or not), a correction, a call. Nothing to alert about, but not a push to be lost either.
    ///   - handledByApp: whether the app stored a message live a moment ago (`AlertLedger`) and so had it, and its
    ///     alert, before the extension looked.
    ///   - fetched: whether the archive could be read; when it could not, nothing is known about the push.
    ///   - canSuppress: whether the app may drop an alert (the notification filtering entitlement). A push that nothing
    ///     explains is dropped too: the server sends one for stanzas that are no message.
    ///   - badge: the number for the icon (`ChatStore.badgeCount`).
    ///   - earlierGeneric: the alerts left as the server worded them since the app was last open (`BadgeLedger`). Each
    ///     stands for a message that could not be found, so the icon counts it on top of the alerting messages.
    public static func decide(
        news: [NotificationPlan], found: Bool, handledByApp: Bool, fetched: Bool, canSuppress: Bool, badge: Int,
        earlierGeneric: Int = 0
    ) -> PushDecision {
        guard fetched else { return undecided(canSuppress: canSuppress) }
        let shown = badge + earlierGeneric
        if let latest = news.last {
            let earlier = Array(news.dropLast().suffix(maxEarlier))
            return .show(latest: latest, earlier: earlier, badge: shown)
        }
        // Without the right to drop an alert, the server's alert stays; when nothing explains the push the badge admits
        // that something is there. Nothing explains a push the server sent for what is no message (presence, typing,
        // receipts, reactions it did not tell apart), so with the right to drop alerts that is what happens to it.
        if canSuppress { return .suppress(badge: shown) }
        return .generic(badge: found || handledByApp ? shown : shown + 1)
    }

    /// What a push is left as when nothing could be found out about it (the archive could not be read, there is no
    /// account or password, time ran out). An alert that says nothing is not worth showing, and has no count on the
    /// icon: it is dropped where that is possible, and the app reads everything when it opens. Without the right to
    /// drop an alert, the server's stays.
    public static func undecided(canSuppress: Bool) -> PushDecision {
        canSuppress ? .suppress(badge: 0) : .generic(badge: nil)
    }

    /// Whether the push is left to show as the server worded it because nothing could be found out about it: the
    /// archive was read, and neither a message, nor the app, nor anything else explains the push, and the alert cannot
    /// be dropped. The icon counts it (see `BadgeLedger`) since there is no stored message to count.
    public static func leavesGenericAlert(
        news: [NotificationPlan], found: Bool, handledByApp: Bool, fetched: Bool, canSuppress: Bool
    ) -> Bool {
        fetched && news.isEmpty && !found && !handledByApp && !canSuppress
    }

    /// What a background refresh shows. No push is there to be rewritten, so each new message is an alert of its own;
    /// when there are many only the newest are shown (the icon badge still counts them all).
    public static func backgroundAlerts(news: [NotificationPlan]) -> [NotificationPlan] {
        Array(news.suffix(maxEarlier + 1))
    }
}

/// A room the notification extension reads the archive of.
public struct PushRoom: Sendable, Equatable {
    public var jid: String
    /// Our nickname in the room, which tells our own messages from everybody else's.
    public var nickname: String
    /// Archive id of the newest stored message: where the app would carry on reading. `nil` when none is stored.
    public var cursor: String?
    /// Muted: nothing is shown for it, but a push may still be about it, and what it holds is stored all the same.
    public var isMuted: Bool

    public init(jid: String, nickname: String, cursor: String? = nil, isMuted: Bool = false) {
        self.jid = jid
        self.nickname = nickname
        self.cursor = cursor
        self.isMuted = isMuted
    }
}

extension ChatStore {
    /// The rooms a push may be about: those the app joins, the ones not muted first and then the muted ones (a push can
    /// be about a muted room too, and finding nothing there would turn it into a generic alert), each group most
    /// recently active first.
    public func roomsForPushCatchUp(accountId: Int64, limit: Int, now: Date = Date()) async throws -> [PushRoom] {
        try await database.writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT room.jid AS jid, room.nickname AS nickname,
                        (SELECT message.serverId FROM message
                         WHERE message.conversationId = conversation.id AND message.serverId IS NOT NULL
                         ORDER BY message.sentAt DESC, message.id DESC LIMIT 1) AS cursor,
                        (conversation.mutedUntil IS NOT NULL AND conversation.mutedUntil > ?) AS isMuted
                    FROM room
                    JOIN conversation ON conversation.accountId = room.accountId AND conversation.jid = room.jid
                    WHERE room.accountId = ? AND room.autojoin = 1
                    ORDER BY isMuted, conversation.lastActivityAt DESC, room.jid
                    LIMIT ?
                    """,
                arguments: [now, accountId, limit])
            return rows.map {
                PushRoom(jid: $0["jid"], nickname: $0["nickname"], cursor: $0["cursor"], isMuted: $0["isMuted"])
            }
        }
    }

    /// Tells the observers (`ValueObservation`) that another process, the notification extension, changed the database:
    /// GRDB can't see the writes of other processes by itself.
    public func notifyExternalChanges() async throws {
        try await database.writer.write { db in try db.notifyChanges(in: DatabaseRegion.fullDatabase) }
    }

    /// The number for the icon badge: what the user asked to be told about and has not seen. It is the number of
    /// alerts there are to be shown, so an alert always has its count and nothing that is not alerted is counted.
    ///
    /// A conversation that is muted counts nothing. In the others the kinds that apply are its own, or `global` when it
    /// follows Settings: with new messages on, every unread message counts; with them off, only the unread mentions
    /// and replies whose kind is on; and each reaction that has not been seen counts when reactions are on.
    public func badgeCount(accountId: Int64, global: NotificationKinds, now: Date = Date()) async throws -> Int {
        try await database.writer.read { db in
            let conversations = try Conversation.fetchAll(
                db,
                sql: """
                    SELECT * FROM conversation
                    WHERE accountId = ? AND (mutedUntil IS NULL OR mutedUntil <= ?)
                      AND (unreadCount > 0 OR unseenReactions > 0)
                    """,
                arguments: [accountId, now])
            var total = 0
            for conversation in conversations {
                let kinds = conversation.notificationKinds ?? global
                if conversation.unreadCount > 0 { total += try Self.alertingUnread(db, conversation, kinds: kinds) }
                if kinds.contains(.reactions) { total += conversation.unseenReactions }
            }
            return total
        }
    }

    /// How many of the unread messages of `conversation` are worth an alert under `kinds`.
    private static func alertingUnread(_ db: Database, _ conversation: Conversation, kinds: NotificationKinds) throws -> Int {
        if kinds.contains(.messages) { return conversation.unreadCount }
        guard kinds.contains(.mentions) || kinds.contains(.replies), let id = conversation.id else { return 0 }
        let nickname: String? =
            conversation.kind == .groupchat
            ? try String.fetchOne(
                db, sql: "SELECT nickname FROM room WHERE accountId = ? AND jid = ?",
                arguments: [conversation.accountId, conversation.jid])
            : nil
        // The unread messages are the newest incoming ones, as many as the counter says.
        let unread = try Message.fetchAll(
            db,
            sql: """
                SELECT * FROM message
                WHERE conversationId = ? AND direction = 'incoming' AND isRetracted = 0
                ORDER BY sentAt DESC, id DESC LIMIT ?
                """,
            arguments: [id, conversation.unreadCount])
        var count = 0
        for message in unread {
            let traits = try noticeTraits(
                db, accountId: conversation.accountId, conversationJid: conversation.jid, kind: conversation.kind,
                body: message.body, replyToStanzaId: message.replyToStanzaId, ownNickname: nickname)
            if kinds.alerts(forMessageWith: traits) { count += 1 }
        }
        return count
    }

    /// Counts a reaction that was alerted, until the conversation is read.
    public func noteUnseenReaction(accountId: Int64, conversationJid: String) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE conversation SET unseenReactions = unseenReactions + 1 WHERE accountId = ? AND jid = ?",
                arguments: [accountId, conversationJid])
        }
    }

    /// Whether alerts about `jid` are silenced right now.
    public func isConversationMuted(accountId: Int64, jid: String, now: Date = Date()) async throws -> Bool {
        try await database.writer.read { db in
            let conversation = try Conversation.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)
            return conversation?.isMuted(at: now) ?? false
        }
    }

    /// What an alert about `jid` is titled: the roster name, else the name the person publishes, else the title of
    /// the conversation (a room's own name), else the address.
    public func notificationTitle(accountId: Int64, jid: String) async throws -> String {
        try await database.writer.read { db in
            let contact = try Contact.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)
            let published = try PeerNameRecord.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)
            let conversation = try Conversation.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)
            let directory = PeerDirectory(contacts: contact.map { [$0] } ?? [], published: published.map { [$0] } ?? [])
            if conversation?.kind != .groupchat, let name = directory.name(for: jid) { return name }
            return conversation?.displayTitle ?? directory.name(for: jid) ?? jid
        }
    }
}
