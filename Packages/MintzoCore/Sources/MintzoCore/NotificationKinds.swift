import Foundation
import GRDB

/// The things Mintzo can alert about. Each one can be switched off in Settings, and for a single chat.
public struct NotificationKinds: OptionSet, Codable, Sendable, Hashable, DatabaseValueConvertible {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Any new message.
    public static let messages = NotificationKinds(rawValue: 1 << 0)
    /// A message in a group that names us.
    public static let mentions = NotificationKinds(rawValue: 1 << 1)
    /// A message that answers one of ours.
    public static let replies = NotificationKinds(rawValue: 1 << 2)
    /// Someone reacted to a message of ours.
    public static let reactions = NotificationKinds(rawValue: 1 << 3)

    public static let all: NotificationKinds = [.messages, .mentions, .replies, .reactions]

    /// Whether a new message is worth an alert. A mention or a reply is alerted when its own kind is on, even if
    /// new messages are off: that is how someone asks to hear about a busy group only when it concerns them.
    public func alerts(forMessageWith traits: NoticeTraits) -> Bool {
        contains(.messages) || (traits.isMention && contains(.mentions)) || (traits.isReply && contains(.replies))
    }
}

/// What a message is, beyond being new, that may make it worth an alert.
public struct NoticeTraits: Sendable, Equatable {
    /// It names us in a group.
    public var isMention: Bool
    /// It answers a message of ours.
    public var isReply: Bool

    public init(isMention: Bool = false, isReply: Bool = false) {
        self.isMention = isMention
        self.isReply = isReply
    }
}

/// What is set for one conversation: silenced for a while, and which kinds of alert it gets.
public struct ConversationAlertSettings: Sendable, Equatable {
    public var isMuted = false
    /// The kinds chosen for this chat, or `nil` when it follows the ones set in Settings.
    public var kinds: NotificationKinds?

    public init(isMuted: Bool = false, kinds: NotificationKinds? = nil) {
        self.isMuted = isMuted
        self.kinds = kinds
    }

    /// The kinds that apply to this conversation.
    public func effectiveKinds(global: NotificationKinds) -> NotificationKinds { kinds ?? global }
}

extension ChatStore {
    /// Whether alerts about `jid` are silenced right now, and the kinds chosen for it. A conversation that is not
    /// known has no settings of its own.
    public func alertSettings(accountId: Int64, jid: String, now: Date = Date()) async throws -> ConversationAlertSettings {
        try await database.writer.read { db in
            guard let conversation = try Conversation
                .filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)
            else { return ConversationAlertSettings() }
            return ConversationAlertSettings(isMuted: conversation.isMuted(at: now), kinds: conversation.notificationKinds)
        }
    }

    /// Chooses the kinds of alert for a conversation; `nil` goes back to following Settings.
    public func setNotificationKinds(conversationId: Int64, _ kinds: NotificationKinds?) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE conversation SET notificationKinds = ? WHERE id = ?", arguments: [kinds, conversationId])
        }
    }

    /// What makes a new message worth an alert beyond being new. `ownNickname` is ours in the group the message is in.
    public func noticeTraits(of incoming: IncomingMessage, ownNickname: String?) async throws -> NoticeTraits {
        try await database.writer.read { db in
            try Self.noticeTraits(
                db, accountId: incoming.accountId, conversationJid: incoming.conversationJid, kind: incoming.kind,
                body: incoming.body, replyToStanzaId: incoming.replyToStanzaId, ownNickname: ownNickname)
        }
    }

    static func noticeTraits(
        _ db: Database, accountId: Int64, conversationJid: String, kind: ConversationKind, body: String,
        replyToStanzaId: String?, ownNickname: String?
    ) throws -> NoticeTraits {
        var traits = NoticeTraits()
        if kind == .groupchat, let ownNickname, !ownNickname.isEmpty {
            traits.isMention = Mentions.isMentioned(ownNickname, in: body)
        }
        if let replied = replyToStanzaId {
            // A one-to-one chat names the message by its id, a group by the id the room gave it.
            traits.isReply =
                try Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS (
                            SELECT 1 FROM message JOIN conversation ON conversation.id = message.conversationId
                            WHERE conversation.accountId = ? AND conversation.jid = ? AND message.direction = 'outgoing'
                              AND (message.stanzaId = ? OR message.serverId = ?))
                        """,
                    arguments: [accountId, conversationJid, replied, replied]) ?? false
        }
        return traits
    }
}
