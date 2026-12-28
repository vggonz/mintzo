import Foundation
import GRDB

public enum ConversationKind: String, Codable, Sendable, DatabaseValueConvertible {
    case chat
    case groupchat
}

public enum MessageDirection: String, Codable, Sendable, DatabaseValueConvertible {
    case incoming
    case outgoing
}

/// Delivery status. Only moves forward (pending → sent → delivered → displayed); `failed` is only reachable from pending/sent.
public enum MessageStatus: String, Codable, Sendable, DatabaseValueConvertible {
    case pending
    case sent
    case delivered
    case displayed
    case failed

    var rank: Int {
        switch self {
        case .failed: return -1
        case .pending: return 0
        case .sent: return 1
        case .delivered: return 2
        case .displayed: return 3
        }
    }

    func canTransition(to next: MessageStatus) -> Bool {
        switch next {
        case .failed: return self == .pending || self == .sent
        default: return next.rank > rank
        }
    }
}

public struct Account: Codable, Sendable, Equatable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "account"

    public var id: Int64?
    public var jid: String
    public var displayName: String?
    public var isEnabled: Bool
    public var createdAt: Date

    public init(id: Int64? = nil, jid: String, displayName: String? = nil, isEnabled: Bool = true, createdAt: Date = Date()) {
        self.id = id
        self.jid = jid
        self.displayName = displayName
        self.isEnabled = isEnabled
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct Conversation: Codable, Sendable, Equatable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "conversation"

    public var id: Int64?
    public var accountId: Int64
    public var jid: String
    public var kind: ConversationKind
    public var title: String?
    public var subject: String?
    public var avatarHash: String?
    public var isPinned: Bool
    public var mutedUntil: Date?
    public var unreadCount: Int
    /// Reactions to messages of ours that were alerted and have not been seen: the icon badge counts them.
    public var unseenReactions: Int
    public var lastMessageId: Int64?
    public var lastActivityAt: Date
    public var omemoEnabled: Bool
    /// The user chose the encryption setting, so it is never changed automatically.
    public var omemoPinned: Bool
    public var createdAt: Date
    /// Text typed in the conversation and not sent yet.
    public var draft: String?
    /// The kinds of alert this conversation gets, or `nil` to follow the ones set in Settings.
    public var notificationKinds: NotificationKinds?
    /// Whether the photos and videos received here are saved to the photo library, or `nil` to follow Settings.
    public var savesMedia: Bool?

    public init(
        id: Int64? = nil,
        accountId: Int64,
        jid: String,
        kind: ConversationKind,
        title: String? = nil,
        subject: String? = nil,
        avatarHash: String? = nil,
        isPinned: Bool = false,
        mutedUntil: Date? = nil,
        unreadCount: Int = 0,
        unseenReactions: Int = 0,
        lastMessageId: Int64? = nil,
        lastActivityAt: Date = Date(),
        omemoEnabled: Bool = false,
        omemoPinned: Bool = false,
        createdAt: Date = Date(),
        draft: String? = nil,
        notificationKinds: NotificationKinds? = nil,
        savesMedia: Bool? = nil
    ) {
        self.id = id
        self.accountId = accountId
        self.jid = jid
        self.kind = kind
        self.title = title
        self.subject = subject
        self.avatarHash = avatarHash
        self.isPinned = isPinned
        self.mutedUntil = mutedUntil
        self.unreadCount = unreadCount
        self.unseenReactions = unseenReactions
        self.lastMessageId = lastMessageId
        self.lastActivityAt = lastActivityAt
        self.omemoEnabled = omemoEnabled
        self.omemoPinned = omemoPinned
        self.createdAt = createdAt
        self.draft = draft
        self.notificationKinds = notificationKinds
        self.savesMedia = savesMedia
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var displayTitle: String { title?.isEmpty == false ? title! : jid }

    public func isMuted(at date: Date = Date()) -> Bool {
        guard let mutedUntil else { return false }
        return mutedUntil > date
    }
}

public struct Message: Codable, Sendable, Equatable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "message"

    public var id: Int64?
    public var conversationId: Int64
    /// Stanza `id` (or `origin-id`, XEP-0359) assigned by the sender.
    public var stanzaId: String
    /// `stanza-id` assigned by the MAM archive or the MUC room (XEP-0359).
    public var serverId: String?
    /// Sender's bare JID (in MUC: the real JID if known, otherwise `room/nick`).
    public var senderJid: String
    public var senderNick: String?
    public var direction: MessageDirection
    public var body: String
    public var sentAt: Date
    public var status: MessageStatus
    public var isEncrypted: Bool
    public var replyToStanzaId: String?
    /// The author of the message answered, as the reply names them (XEP-0461 `to`); only set on messages we send.
    public var replyToJid: String?
    /// The quote of the message answered, as it goes in front of the text for clients that do not know replies
    /// (XEP-0428). On a message we send, it is added to the body on the way out; on a received one, it was taken
    /// out of the body and is kept for when the message answered is not in the history.
    public var replyQuote: String?
    public var editedAt: Date?
    public var isRetracted: Bool
    /// The sender asked for chat markers (XEP-0333), so a `displayed` marker is welcome.
    public var isMarkable: Bool
    /// The message was end-to-end encrypted and could not be read, so `body` is empty. The fallback text that
    /// senders attach for clients without encryption support is deliberately not stored.
    public var decryptionFailed: Bool
    /// Why an outgoing message could not be sent (shown with the failed status), in the user's words.
    public var sendError: String?
    /// XEP-0421 `occupant-id` the room gave the sender of a room message, when it gives them. Unlike the nickname,
    /// which somebody else can take over once its owner has left, it tells who may retract or correct the message.
    public var occupantId: String?

    public init(
        id: Int64? = nil,
        conversationId: Int64,
        stanzaId: String,
        serverId: String? = nil,
        senderJid: String,
        senderNick: String? = nil,
        direction: MessageDirection,
        body: String,
        sentAt: Date,
        status: MessageStatus,
        isEncrypted: Bool = false,
        replyToStanzaId: String? = nil,
        replyToJid: String? = nil,
        replyQuote: String? = nil,
        editedAt: Date? = nil,
        isRetracted: Bool = false,
        isMarkable: Bool = false,
        decryptionFailed: Bool = false,
        sendError: String? = nil,
        occupantId: String? = nil
    ) {
        self.id = id
        self.conversationId = conversationId
        self.stanzaId = stanzaId
        self.serverId = serverId
        self.senderJid = senderJid
        self.senderNick = senderNick
        self.direction = direction
        self.body = body
        self.sentAt = sentAt
        self.status = status
        self.isEncrypted = isEncrypted
        self.replyToStanzaId = replyToStanzaId
        self.replyToJid = replyToJid
        self.replyQuote = replyQuote
        self.editedAt = editedAt
        self.isRetracted = isRetracted
        self.isMarkable = isMarkable
        self.decryptionFailed = decryptionFailed
        self.sendError = sendError
        self.occupantId = occupantId
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct Attachment: Codable, Sendable, Equatable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "attachment"

    public var id: Int64?
    public var messageId: Int64
    public var url: String
    public var localPath: String?
    public var mimeType: String?
    public var fileName: String?
    public var byteSize: Int64?
    public var width: Int?
    public var height: Int?
    public var durationMs: Int?
    /// Key+IV (AES-256-GCM) for OMEMO `aesgcm://` attachments. Never written to logs.
    public var encryptionSecret: Data?
    /// When the user freed the file from this device. A freed attachment is not fetched again by itself; it is
    /// fetched when the user asks for it, which clears this.
    public var freedAt: Date?
    /// When the file was saved to the photo library, so that fetching it again does not save it twice.
    public var savedToLibraryAt: Date?

    public init(
        id: Int64? = nil,
        messageId: Int64,
        url: String,
        localPath: String? = nil,
        mimeType: String? = nil,
        fileName: String? = nil,
        byteSize: Int64? = nil,
        width: Int? = nil,
        height: Int? = nil,
        durationMs: Int? = nil,
        encryptionSecret: Data? = nil,
        freedAt: Date? = nil,
        savedToLibraryAt: Date? = nil
    ) {
        self.id = id
        self.messageId = messageId
        self.url = url
        self.localPath = localPath
        self.mimeType = mimeType
        self.fileName = fileName
        self.byteSize = byteSize
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.encryptionSecret = encryptionSecret
        self.freedAt = freedAt
        self.savedToLibraryAt = savedToLibraryAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct ReactionRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "reaction"

    public var messageId: Int64
    public var senderKey: String
    public var emoji: String
    public var reactedAt: Date

    public init(messageId: Int64, senderKey: String, emoji: String, reactedAt: Date) {
        self.messageId = messageId
        self.senderKey = senderKey
        self.emoji = emoji
        self.reactedAt = reactedAt
    }
}
