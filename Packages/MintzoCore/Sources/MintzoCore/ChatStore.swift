import Foundation
import GRDB

public struct AttachmentDraft: Sendable, Equatable {
    /// Where the file can be fetched; empty for a file that is still to be uploaded.
    public var url: String
    /// A file already on this device, named relative to the attachments directory.
    public var localPath: String?
    public var mimeType: String?
    public var fileName: String?
    public var byteSize: Int64?
    public var width: Int?
    public var height: Int?
    public var durationMs: Int?
    public var encryptionSecret: Data?

    public init(
        url: String, localPath: String? = nil, mimeType: String? = nil, fileName: String? = nil, byteSize: Int64? = nil,
        width: Int? = nil, height: Int? = nil, durationMs: Int? = nil, encryptionSecret: Data? = nil
    ) {
        self.url = url
        self.localPath = localPath
        self.mimeType = mimeType
        self.fileName = fileName
        self.byteSize = byteSize
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.encryptionSecret = encryptionSecret
    }
}

/// Received message (live, via carbon or MAM) ready to be persisted.
public struct IncomingMessage: Sendable, Equatable {
    public var accountId: Int64
    public var conversationJid: String
    public var kind: ConversationKind
    public var stanzaId: String
    public var serverId: String?
    public var senderJid: String
    public var senderNick: String?
    public var direction: MessageDirection
    public var body: String
    public var sentAt: Date
    public var isEncrypted: Bool
    public var replyToStanzaId: String?
    /// `false` for old MAM history or own messages.
    public var countsAsUnread: Bool
    public var isMarkable: Bool
    /// Encrypted content that could not be read; `body` must then be empty.
    public var decryptionFailed: Bool
    public var attachments: [AttachmentDraft]
    /// XEP-0308: the `id` of the message this one corrects. Without such a message, it is stored as a new one.
    public var replaces: String?
    /// A tombstone (XEP-0424): the message existed and was taken back; there is nothing to show.
    public var isRetracted: Bool
    /// The quote of the message answered that the sender put in front of the text (XEP-0428), kept for when that
    /// message is not in the history.
    public var replyQuote: String?
    /// XEP-0421 `occupant-id` of the sender of a room message. Never set for our own messages.
    public var occupantId: String?

    public init(
        accountId: Int64, conversationJid: String, kind: ConversationKind, stanzaId: String,
        serverId: String? = nil, senderJid: String, senderNick: String? = nil,
        direction: MessageDirection, body: String, sentAt: Date, isEncrypted: Bool = false,
        replyToStanzaId: String? = nil, countsAsUnread: Bool = true, isMarkable: Bool = false,
        decryptionFailed: Bool = false, attachments: [AttachmentDraft] = [], replaces: String? = nil,
        isRetracted: Bool = false, replyQuote: String? = nil, occupantId: String? = nil
    ) {
        self.accountId = accountId
        self.conversationJid = conversationJid
        self.kind = kind
        self.stanzaId = stanzaId
        self.serverId = serverId
        self.senderJid = senderJid
        self.senderNick = senderNick
        self.direction = direction
        self.body = body
        self.sentAt = sentAt
        self.isEncrypted = isEncrypted
        self.replyToStanzaId = replyToStanzaId
        self.countsAsUnread = countsAsUnread
        self.isMarkable = isMarkable
        self.decryptionFailed = decryptionFailed
        self.attachments = attachments
        self.replaces = replaces
        self.isRetracted = isRetracted
        self.replyQuote = replyQuote
        self.occupantId = occupantId
    }
}

public enum IngestResult: Sendable, Equatable {
    /// New message.
    case inserted(Message)
    /// Already existed (MUC echo, carbon or MAM copy of our own message); `serverId`/status were filled in.
    case merged(Message)
    /// Exact duplicate (same `serverId`).
    case duplicate(Message)
    /// It was the corrected text of a stored message (XEP-0308), which now carries it.
    case corrected(Message)

    public var message: Message {
        switch self {
        case .inserted(let m), .merged(let m), .duplicate(let m), .corrected(let m): return m
        }
    }
}

public enum ReactionApplyResult: Sendable, Equatable {
    case applied(messageId: Int64)
    case unknownTarget
    /// A more recent update from the same sender already existed (out-of-order MAM).
    case stale
}

/// What an update of somebody's reactions changed, for deciding whether it is worth an alert.
public struct ReactionUpdate: Sendable, Equatable {
    public var result: ReactionApplyResult
    /// The emojis the sender had not used on the message before.
    public var added: [String] = []
    /// Whether the sender's set of reactions is not what it was.
    public var changed = false
    /// The message the reactions are about, when it is one of ours.
    public var ownMessage: ReactedMessage?
}

/// A message of ours somebody reacted to.
public struct ReactedMessage: Sendable, Equatable {
    public var body: String
    public var attachmentKind: AttachmentKind?
}

public struct ConversationListItem: Sendable, Equatable, Identifiable, FetchableRecord {
    public var conversation: Conversation
    public var lastBody: String?
    public var lastDirection: MessageDirection?
    public var lastStatus: MessageStatus?
    public var lastDecryptionFailed: Bool
    /// The last message was taken back (XEP-0424).
    public var lastIsRetracted: Bool
    /// What the last message carries, when it is a file.
    public var lastAttachmentKind: AttachmentKind?
    /// What kind of room a group conversation is, when the room has said; always `nil` for a one-to-one chat.
    public var roomKind: RoomKind?

    public var id: Int64 { conversation.id ?? 0 }

    /// Whether `filter` shows this conversation.
    public func isShown(by filter: ConversationFilter) -> Bool {
        filter.includes(conversation.kind, roomKind: roomKind)
    }

    public init(row: Row) throws {
        conversation = try Conversation(row: row)
        lastBody = row["lastBody"]
        lastDirection = row["lastDirection"]
        lastStatus = row["lastStatus"]
        lastDecryptionFailed = row["lastDecryptionFailed"] ?? false
        lastIsRetracted = row["lastIsRetracted"] ?? false
        roomKind = row["roomKind"]
        if row["lastAttachmentId"] as Int64? != nil {
            lastAttachmentKind = AttachmentKind(mimeType: row["lastAttachmentMime"], fileName: row["lastAttachmentName"])
        }
    }
}

public struct MessageRow: Sendable, Equatable, Identifiable {
    public var message: Message
    public var attachments: [Attachment]
    public var reactions: [ReactionSummary]
    /// The message this one answers (XEP-0461), when it is a reply.
    public var replyTo: ReplyContext?

    public var id: Int64 { message.id ?? 0 }

    public init(
        message: Message, attachments: [Attachment] = [], reactions: [ReactionSummary] = [], replyTo: ReplyContext? = nil
    ) {
        self.message = message
        self.attachments = attachments
        self.reactions = reactions
        self.replyTo = replyTo
    }

    /// The id a reply names this message by (XEP-0461): in a group the one the room gave it, so a message the room has
    /// not archived cannot be answered; elsewhere the id it was sent with. `nil` for a message nobody can answer yet.
    public func replyId(inGroup: Bool) -> String? {
        if message.isRetracted || message.decryptionFailed { return nil }
        if message.direction == .outgoing, message.status == .pending || message.status == .failed { return nil }
        return inGroup ? message.serverId : message.stanzaId
    }

    /// What a quote of this message shows: its text without the quote it carries, or the name of the file it shares.
    public var quotableText: String {
        if !message.body.isEmpty { return MessageText.withoutQuotes(message.body) }
        return attachments.first.map { $0.fileName ?? $0.url } ?? ""
    }
}

/// Chat persistence operations. All are atomic (one transaction per call).
public struct ChatStore: Sendable {
    public let database: MintzoDatabase

    public init(database: MintzoDatabase) {
        self.database = database
    }

    // MARK: Accounts and conversations

    public func upsertAccount(jid: String, displayName: String? = nil) async throws -> Account {
        try await database.writer.write { db in
            if var existing = try Account.filter(Column("jid") == jid).fetchOne(db) {
                if let displayName, existing.displayName != displayName {
                    existing.displayName = displayName
                    try existing.update(db)
                }
                return existing
            }
            var account = Account(jid: jid, displayName: displayName)
            try account.insert(db)
            return account
        }
    }

    @discardableResult
    public func conversation(accountId: Int64, jid: String, kind: ConversationKind, title: String? = nil) async throws -> Conversation {
        try await database.writer.write { db in
            try Self.upsertConversation(db, accountId: accountId, jid: jid, kind: kind, title: title)
        }
    }

    public func markRead(conversationId: Int64) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE conversation SET unreadCount = 0, unseenReactions = 0 WHERE id = ?", arguments: [conversationId])
        }
    }

    public func setPinned(conversationId: Int64, _ pinned: Bool) async throws {
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE conversation SET isPinned = ? WHERE id = ?", arguments: [pinned, conversationId])
        }
    }

    public func setMuted(conversationId: Int64, until: Date?) async throws {
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE conversation SET mutedUntil = ? WHERE id = ?", arguments: [until, conversationId])
        }
    }

    /// Keeps what the user typed so it survives leaving the chat or closing the app. Blank text clears the draft.
    public func setDraft(conversationId: Int64, _ text: String) async throws {
        let draft = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE conversation SET draft = ? WHERE id = ? AND draft IS NOT ?",
                arguments: [draft, conversationId, draft])
        }
    }

    /// `pinned` records that the user chose the setting, so it is no longer changed automatically.
    public func setOMEMOEnabled(conversationId: Int64, _ enabled: Bool, pinned: Bool = true) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE conversation SET omemoEnabled = ?, omemoPinned = omemoPinned OR ? WHERE id = ?",
                arguments: [enabled, pinned, conversationId])
        }
    }

    /// Turns OMEMO on for a chat the user has not decided about. Returns whether it changed. A group chat is only
    /// switched on when the caller has checked that the room can be encrypted (`includingGroups`).
    @discardableResult
    public func enableOMEMOIfUndecided(conversationId: Int64, includingGroups: Bool = false) async throws -> Bool {
        try await database.writer.write { db in
            try db.execute(
                sql: """
                    UPDATE conversation SET omemoEnabled = 1
                    WHERE id = ? AND (kind = 'chat' OR (? AND kind = 'groupchat')) AND omemoPinned = 0 AND omemoEnabled = 0
                    """,
                arguments: [conversationId, includingGroups])
            return db.changesCount > 0
        }
    }

    public func setSubject(conversationId: Int64, _ subject: String?) async throws {
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE conversation SET subject = ? WHERE id = ?", arguments: [subject, conversationId])
        }
    }

    // MARK: Messages

    public func ingest(_ incoming: IncomingMessage) async throws -> IngestResult {
        try await database.writer.write { db in
            var conversation = try Self.upsertConversation(
                db, accountId: incoming.accountId, jid: incoming.conversationJid, kind: incoming.kind, title: nil)
            let conversationId = conversation.id!

            if let known = try Self.knownCorrection(
                db, conversationId: conversationId, serverId: incoming.serverId, stanzaId: incoming.stanzaId,
                senderJid: incoming.senderJid) {
                return .duplicate(known)
            }

            if let serverId = incoming.serverId,
               let existing = try Message
                .filter(Column("conversationId") == conversationId && Column("serverId") == serverId)
                .fetchOne(db) {
                // The archive kept the place of a message that was retracted after we stored it.
                if incoming.isRetracted { return .merged(try Self.retract(db, message: existing).message) }
                return .duplicate(existing)
            }

            if var existing = try Message
                .filter(Column("conversationId") == conversationId
                        && Column("stanzaId") == incoming.stanzaId
                        && Column("senderJid") == incoming.senderJid
                        && Column("direction") == incoming.direction)
                .fetchOne(db) {
                if incoming.isRetracted { return .merged(try Self.retract(db, message: existing).message) }
                var changed = false
                if existing.serverId == nil, let serverId = incoming.serverId {
                    existing.serverId = serverId
                    changed = true
                }
                if existing.direction == .outgoing, existing.status.canTransition(to: .sent) {
                    existing.status = .sent
                    changed = true
                }
                if changed { try existing.update(db, columns: [Column("serverId"), Column("status")]) }
                return .merged(existing)
            }

            if let replaces = incoming.replaces, !incoming.isRetracted, incoming.attachments.isEmpty,
               let result = try Self.applyCorrection(db, incoming: incoming, replaces: replaces, conversationId: conversationId) {
                return result
            }

            var message = Message(
                conversationId: conversationId,
                stanzaId: incoming.stanzaId,
                serverId: incoming.serverId,
                senderJid: incoming.senderJid,
                senderNick: incoming.senderNick,
                direction: incoming.direction,
                body: incoming.body,
                sentAt: incoming.sentAt,
                status: incoming.direction == .outgoing ? .sent : .delivered,
                isEncrypted: incoming.isEncrypted,
                replyToStanzaId: incoming.replyToStanzaId,
                replyQuote: incoming.replyQuote,
                isRetracted: incoming.isRetracted,
                isMarkable: incoming.isMarkable,
                decryptionFailed: incoming.decryptionFailed,
                occupantId: incoming.occupantId
            )
            try message.insert(db)
            try Self.insertAttachments(incoming.attachments, of: message, db)
            // A contact who writes with OMEMO gets OMEMO back, unless the user chose otherwise for this chat.
            if incoming.isEncrypted, incoming.kind == .chat, !conversation.omemoPinned, !conversation.omemoEnabled {
                conversation.omemoEnabled = true
            }
            try Self.touchConversation(
                db, conversation: conversation, message: message,
                incrementUnread: incoming.direction == .incoming && incoming.countsAsUnread)
            return .inserted(message)
        }
    }

    public func queueOutgoing(
        accountId: Int64, conversationJid: String, kind: ConversationKind, myJid: String,
        stanzaId: String, body: String, replyToStanzaId: String? = nil, replyToJid: String? = nil,
        replyQuote: String? = nil, isEncrypted: Bool = false,
        attachments: [AttachmentDraft] = [], now: Date = Date()
    ) async throws -> Message {
        try await database.writer.write { db in
            let conversation = try Self.upsertConversation(
                db, accountId: accountId, jid: conversationJid, kind: kind, title: nil)
            var message = Message(
                conversationId: conversation.id!, stanzaId: stanzaId, senderJid: myJid,
                direction: .outgoing, body: body, sentAt: now, status: .pending,
                isEncrypted: isEncrypted, replyToStanzaId: replyToStanzaId, replyToJid: replyToJid,
                replyQuote: replyQuote)
            try message.insert(db)
            try Self.insertAttachments(attachments, of: message, db)
            try Self.touchConversation(db, conversation: conversation, message: message, incrementUnread: false)
            return message
        }
    }

    private static func insertAttachments(_ drafts: [AttachmentDraft], of message: Message, _ db: Database) throws {
        for draft in drafts {
            var attachment = Attachment(
                messageId: message.id!, url: draft.url, localPath: draft.localPath, mimeType: draft.mimeType,
                fileName: draft.fileName, byteSize: draft.byteSize, width: draft.width, height: draft.height,
                durationMs: draft.durationMs, encryptionSecret: draft.encryptionSecret)
            try attachment.insert(db)
        }
    }

    /// Advances the status of an outgoing message. Returns `false` if the transition is not allowed.
    /// `error` explains a `failed` status to the user.
    @discardableResult
    public func updateStatus(
        conversationId: Int64, stanzaId: String, to status: MessageStatus, error: String? = nil
    ) async throws -> Bool {
        try await database.writer.write { db in
            guard var message = try Message
                .filter(Column("conversationId") == conversationId
                        && Column("stanzaId") == stanzaId
                        && Column("direction") == MessageDirection.outgoing)
                .fetchOne(db),
                message.status.canTransition(to: status)
            else { return false }
            message.status = status
            message.sendError = status == .failed ? error : nil
            try message.update(db, columns: [Column("status"), Column("sendError")])
            return true
        }
    }

    /// Puts messages back in the queue that were written to a stream that ended before there was any sign the server
    /// had them. A message the server has given an id to (it came back, or the archive has it) is left alone.
    /// Returns how many were queued again.
    @discardableResult
    public func requeueUnconfirmed(accountId: Int64, stanzaIds: [String]) async throws -> Int {
        guard !stanzaIds.isEmpty else { return 0 }
        return try await database.writer.write { db in
            try db.execute(
                sql: """
                    UPDATE message SET status = 'pending'
                    WHERE direction = 'outgoing' AND status = 'sent' AND serverId IS NULL
                      AND stanzaId IN (\(databaseQuestionMarks(count: stanzaIds.count)))
                      AND conversationId IN (SELECT id FROM conversation WHERE accountId = ?)
                    """,
                arguments: StatementArguments(stanzaIds.map(\.databaseValue) + [accountId.databaseValue]))
            return db.changesCount
        }
    }

    /// Puts a failed outgoing message back in the queue. Returns `false` if it was not failed.
    /// `unencrypted` is the user's explicit choice to send a message in the clear after encryption was not possible.
    @discardableResult
    public func retryFailed(conversationId: Int64, stanzaId: String, unencrypted: Bool = false) async throws -> Bool {
        try await database.writer.write { db in
            try db.execute(
                sql: """
                    UPDATE message SET status = 'pending', sendError = NULL,
                                       isEncrypted = CASE WHEN ? THEN 0 ELSE isEncrypted END
                    WHERE conversationId = ? AND stanzaId = ? AND direction = 'outgoing' AND status = 'failed'
                    """,
                arguments: [unencrypted, conversationId, stanzaId])
            return db.changesCount > 0
        }
    }

    /// Whether a message is already stored, by archive id or by stanza id and sender. Synchronous because the
    /// decryption pipeline needs the answer before it decides whether to use up a one-time key.
    /// Each lookup starts from the account's conversations and probes the per-conversation indexes, so its cost does not
    /// grow with the number of stored messages.
    public func hasMessage(accountId: Int64, serverId: String?, stanzaId: String?, senderJid: String) -> Bool {
        let found: Bool? = try? database.writer.read { db in
            if let serverId, try Self.exists(db, sql: """
                SELECT EXISTS (
                    SELECT 1 FROM conversation JOIN message ON message.conversationId = conversation.id
                    WHERE conversation.accountId = ? AND message.serverId = ?)
                """, arguments: [accountId, serverId]) { return true }
            if let stanzaId, try Self.exists(db, sql: """
                SELECT EXISTS (
                    SELECT 1 FROM conversation JOIN message ON message.conversationId = conversation.id
                    WHERE conversation.accountId = ? AND message.stanzaId = ? AND message.senderJid = ?)
                """, arguments: [accountId, stanzaId, senderJid]) { return true }
            if let serverId, try Self.exists(db, sql: """
                SELECT EXISTS (
                    SELECT 1 FROM message_correction
                    JOIN message ON message.id = message_correction.messageId
                    JOIN conversation ON conversation.id = message.conversationId
                    WHERE message_correction.serverId = ? AND conversation.accountId = ?)
                """, arguments: [serverId, accountId]) { return true }
            if let stanzaId, try Self.exists(db, sql: """
                SELECT EXISTS (
                    SELECT 1 FROM message_correction
                    JOIN message ON message.id = message_correction.messageId
                    JOIN conversation ON conversation.id = message.conversationId
                    WHERE message_correction.stanzaId = ? AND message_correction.senderJid = ?
                      AND conversation.accountId = ?)
                """, arguments: [stanzaId, senderJid, accountId]) { return true }
            return false
        }
        return found ?? false
    }

    private static func exists(_ db: Database, sql: String, arguments: StatementArguments) throws -> Bool {
        try Bool.fetchOne(db, sql: sql, arguments: arguments) ?? false
    }

    /// Outgoing messages not yet confirmed, in send order, to retry after reconnecting.
    public func pendingOutgoing(accountId: Int64) async throws -> [Message] {
        try await database.writer.read { db in
            try Self.pendingOutgoingRows(db, accountId: accountId).map { try Message(row: $0) }
        }
    }

    /// The messages of `pendingOutgoing`, with the address and kind of their conversation as `conversationJid` and
    /// `conversationKind`. The statement is pinned to the partial index of waiting messages and walks it first: left to
    /// itself, SQLite starts from the conversations and reads each one's whole history.
    static func pendingOutgoingRows(_ db: Database, accountId: Int64) throws -> [Row] {
        try Row.fetchAll(db, sql: """
            SELECT message.*, conversation.jid AS conversationJid, conversation.kind AS conversationKind
            FROM message INDEXED BY message_pending
            CROSS JOIN conversation ON conversation.id = message.conversationId
            WHERE conversation.accountId = ? AND message.direction = 'outgoing' AND message.status = 'pending'
            ORDER BY message.sentAt, message.id
            """, arguments: [accountId])
    }

    public func messageRows(conversationId: Int64, limit: Int = 50, myKey: String) async throws -> [MessageRow] {
        try await database.writer.read { db in
            try Self.fetchMessageRows(db, conversationId: conversationId, limit: limit, myKey: myKey)
        }
    }

    public func search(accountId: Int64, text: String, limit: Int = 50) async throws -> [Message] {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else { return [] }
        return try await database.writer.read { db in
            try Message.fetchAll(db, sql: """
                SELECT message.* FROM message
                JOIN message_ft ON message_ft.rowid = message.id AND message_ft MATCH ?
                JOIN conversation ON conversation.id = message.conversationId
                WHERE conversation.accountId = ? AND message.isRetracted = 0
                ORDER BY message.sentAt DESC LIMIT ?
                """, arguments: [pattern, accountId, limit])
        }
    }

    /// How many messages of the conversation are as new as the given one or newer: the number a window of the
    /// newest messages must have to reach it. 0 when the message does not exist.
    public func messageDepth(messageId: Int64) async throws -> Int {
        try await database.writer.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM message AS newer JOIN message AS target ON target.id = ?
                WHERE newer.conversationId = target.conversationId
                  AND (newer.sentAt > target.sentAt OR (newer.sentAt = target.sentAt AND newer.id >= target.id))
                """, arguments: [messageId]) ?? 0
        }
    }

    /// What a search for the message a quote came from found, and where, for the diagnostics log.
    public struct QuoteLookup: Sendable, Equatable {
        public enum Stage: String, Sendable, Equatable {
            /// Among the newest messages before the quoting one.
            case recent
            /// Through the full-text index, over the whole conversation.
            case conversation
        }

        public let messageId: Int64?
        /// Where the message was found; `nil` when it was not.
        public let stage: Stage?
        public let tier: QuoteResolver.Tier?
        /// How many messages were compared in the first stage and in the second.
        public let recentCount: Int
        public let indexedCount: Int

        /// One line that says what happened, with no part of the quote in it.
        public var summary: String {
            let counts = "recent=\(recentCount) indexed=\(indexedCount)"
            guard let stage, let tier else { return "not found (\(counts))" }
            return "found by \(tier.rawValue) in \(stage.rawValue) (\(counts))"
        }
    }

    /// The message a quote written as text (lines starting with `>`) came from: the newest one before `messageId`, in
    /// the same conversation, that says what the quote says. Only the latest `lookback` messages are compared first;
    /// when none of them says it, the conversation's full-text index brings up the older messages that have the
    /// quote's words.
    public func lookUpQuote(
        messageId: Int64, quote: String, lookback: Int = 500, indexedLimit: Int = 200
    ) async throws -> QuoteLookup {
        let recent = try await database.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT earlier.id, earlier.body FROM message AS earlier JOIN message AS target ON target.id = ?
                WHERE earlier.conversationId = target.conversationId AND earlier.isRetracted = 0 AND earlier.body != ''
                  AND (earlier.sentAt < target.sentAt OR (earlier.sentAt = target.sentAt AND earlier.id < target.id))
                ORDER BY earlier.sentAt DESC, earlier.id DESC LIMIT ?
                """, arguments: [messageId, lookback]).map {
                QuoteResolver.Candidate(id: $0["id"], body: $0["body"])
            }
        }
        if let match = QuoteResolver.resolve(quote: quote, candidates: recent) {
            return QuoteLookup(
                messageId: match.id, stage: .recent, tier: match.tier, recentCount: recent.count, indexedCount: 0)
        }
        let words = QuoteResolver.searchWords(of: quote).joined(separator: " ")
        guard recent.count >= lookback, let pattern = FTS5Pattern(matchingAllPrefixesIn: words) else {
            return QuoteLookup(messageId: nil, stage: nil, tier: nil, recentCount: recent.count, indexedCount: 0)
        }
        let indexed = try await database.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT earlier.id, earlier.body FROM message AS earlier JOIN message AS target ON target.id = ?
                JOIN message_ft ON message_ft.rowid = earlier.id AND message_ft MATCH ?
                WHERE earlier.conversationId = target.conversationId AND earlier.isRetracted = 0 AND earlier.body != ''
                  AND (earlier.sentAt < target.sentAt OR (earlier.sentAt = target.sentAt AND earlier.id < target.id))
                ORDER BY earlier.sentAt DESC, earlier.id DESC LIMIT ?
                """, arguments: [messageId, pattern, indexedLimit]).map {
                QuoteResolver.Candidate(id: $0["id"], body: $0["body"])
            }
        }
        let match = QuoteResolver.resolve(quote: quote, candidates: indexed)
        return QuoteLookup(
            messageId: match?.id, stage: match == nil ? nil : .conversation, tier: match?.tier,
            recentCount: recent.count, indexedCount: indexed.count)
    }

    // MARK: Reactions (XEP-0444)

    /// Replaces the set of reactions by `senderKey` on the message (XEP-0444 semantics:
    /// every stanza carries the full current set; empty = retract all).
    public func applyReactions(
        conversationId: Int64, target: ReactionTarget, senderKey: String, emojis: [String], at date: Date
    ) async throws -> ReactionApplyResult {
        try await database.writer.write { db in
            try Self.applyReactions(db, conversationId: conversationId, target: target, senderKey: senderKey, emojis: emojis, at: date)
                .result
        }
    }

    /// The same for a reaction that arrived from the network, which names the conversation by address.
    public func applyReactions(
        accountId: Int64, conversationJid: String, target: ReactionTarget, senderKey: String, emojis: [String], at date: Date
    ) async throws -> ReactionApplyResult {
        try await applyIncomingReactions(
            accountId: accountId, conversationJid: conversationJid, target: target, senderKey: senderKey, emojis: emojis,
            at: date
        ).result
    }

    /// Like `applyReactions(accountId:…)`, and tells what changed: whether the reactions are new, and whether they are
    /// about a message of ours.
    public func applyIncomingReactions(
        accountId: Int64, conversationJid: String, target: ReactionTarget, senderKey: String, emojis: [String], at date: Date
    ) async throws -> ReactionUpdate {
        try await database.writer.write { db in
            guard let conversationId = try Int64.fetchOne(
                db, sql: "SELECT id FROM conversation WHERE accountId = ? AND jid = ?", arguments: [accountId, conversationJid])
            else { return ReactionUpdate(result: .unknownTarget) }
            return try Self.applyReactions(
                db, conversationId: conversationId, target: target, senderKey: senderKey, emojis: emojis, at: date)
        }
    }

    private static func applyReactions(
        _ db: Database, conversationId: Int64, target: ReactionTarget, senderKey: String, emojis: [String], at date: Date
    ) throws -> ReactionUpdate {
        let normalized = ReactionRules.normalize(emojis)
        let request: QueryInterfaceRequest<Message>
        switch target {
        case .stanzaId(let id):
            request = Message.filter(Column("conversationId") == conversationId && Column("stanzaId") == id)
        case .serverId(let id):
            request = Message.filter(Column("conversationId") == conversationId && Column("serverId") == id)
        }
        guard let message = try request.order(Column("sentAt").desc).fetchOne(db), let messageId = message.id else {
            return ReactionUpdate(result: .unknownTarget)
        }

        let theirs = ReactionRecord.filter(Column("messageId") == messageId && Column("senderKey") == senderKey)
        let existing = try theirs.fetchAll(db)
        if let newest = existing.map(\.reactedAt).max(), newest > date {
            return ReactionUpdate(result: .stale)
        }
        try theirs.deleteAll(db)
        for emoji in normalized {
            try ReactionRecord(messageId: messageId, senderKey: senderKey, emoji: emoji, reactedAt: date).insert(db)
        }
        // A retraction leaves a marker with no emoji, so that replaying the older reactions from the archive stays stale.
        if normalized.isEmpty {
            try ReactionRecord(messageId: messageId, senderKey: senderKey, emoji: "", reactedAt: date).insert(db)
        }
        let before = Set(existing.map(\.emoji).filter { !$0.isEmpty })
        var update = ReactionUpdate(result: .applied(messageId: messageId))
        update.added = normalized.filter { !before.contains($0) }
        update.changed = before != Set(normalized)
        if message.direction == .outgoing, !message.isRetracted {
            let attachment = try Attachment.filter(Column("messageId") == messageId).order(Column("id")).fetchOne(db)
            update.ownMessage = ReactedMessage(
                body: message.body,
                attachmentKind: attachment.map { AttachmentKind(mimeType: $0.mimeType, fileName: $0.fileName) })
        }
        return update
    }

    public func reactionSummaries(messageIds: [Int64], myKey: String) async throws -> [Int64: [ReactionSummary]] {
        try await database.writer.read { db in
            try Self.fetchReactionSummaries(db, messageIds: messageIds, myKey: myKey)
        }
    }

    // MARK: Observation for the UI

    public func conversationListStream(accountId: Int64) -> AsyncThrowingStream<[ConversationListItem], Error> {
        let observation = ValueObservation.tracking { db in
            try ConversationListItem.fetchAll(db, sql: """
                SELECT conversation.*,
                       substr(message.body, 1, 500) AS lastBody,
                       message.direction AS lastDirection,
                       message.status AS lastStatus,
                       message.decryptionFailed AS lastDecryptionFailed,
                       message.isRetracted AS lastIsRetracted,
                       attachment.id AS lastAttachmentId,
                       attachment.mimeType AS lastAttachmentMime,
                       attachment.fileName AS lastAttachmentName,
                       room.kind AS roomKind
                FROM conversation
                LEFT JOIN message ON message.id = conversation.lastMessageId
                LEFT JOIN attachment ON attachment.id = (
                    SELECT MIN(id) FROM attachment WHERE attachment.messageId = message.id)
                LEFT JOIN room ON room.accountId = conversation.accountId AND room.jid = conversation.jid
                WHERE conversation.accountId = ?
                ORDER BY conversation.isPinned DESC, conversation.lastActivityAt DESC
                """, arguments: [accountId])
        }
        return Self.stream(observation, in: database.writer)
    }

    public func messageRowsStream(conversationId: Int64, limit: Int = 100, myKey: String) -> AsyncThrowingStream<[MessageRow], Error> {
        let observation = ValueObservation.tracking { db in
            try Self.fetchMessageRows(db, conversationId: conversationId, limit: limit, myKey: myKey)
        }
        return Self.stream(observation, in: database.writer)
    }

    /// Streams what the observation fetches, skipping fetches that return what was already delivered: a write
    /// anywhere in the tracked tables (another chat's message, a delivery receipt) re-runs the query, but the
    /// screen only needs to hear about real changes.
    static func stream<Value: Sendable & Equatable>(
        _ observation: ValueObservation<ValueReducers.Fetch<Value>>, in writer: any DatabaseWriter
    ) -> AsyncThrowingStream<Value, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in observation.removeDuplicates().values(in: writer) {
                        continuation.yield(value)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Internals

    static func upsertConversation(
        _ db: Database, accountId: Int64, jid: String, kind: ConversationKind, title: String?
    ) throws -> Conversation {
        if var existing = try Conversation
            .filter(Column("accountId") == accountId && Column("jid") == jid)
            .fetchOne(db) {
            if let title, !title.isEmpty, existing.title != title {
                existing.title = title
                try existing.update(db)
            }
            return existing
        }
        var conversation = Conversation(accountId: accountId, jid: jid, kind: kind, title: title)
        try conversation.insert(db)
        return conversation
    }

    private static func touchConversation(
        _ db: Database, conversation: Conversation, message: Message, incrementUnread: Bool
    ) throws {
        var conversation = conversation
        let isNewest = conversation.lastMessageId == nil || message.sentAt >= conversation.lastActivityAt
        if isNewest {
            conversation.lastMessageId = message.id
            conversation.lastActivityAt = message.sentAt
        }
        if incrementUnread { conversation.unreadCount += 1 }
        try conversation.update(db)
    }

    private static func fetchMessageRows(
        _ db: Database, conversationId: Int64, limit: Int, myKey: String
    ) throws -> [MessageRow] {
        let messages = try Message.filter(Column("conversationId") == conversationId)
            .order(Column("sentAt").desc, Column("id").desc).limit(limit).fetchAll(db).reversed()
        let ids = messages.compactMap(\.id)

        let attachments = Dictionary(grouping: try Attachment.filter(ids.contains(Column("messageId"))).fetchAll(db), by: \.messageId)
        let reactions = try fetchReactionSummaries(db, messageIds: ids, myKey: myKey)
        let replies = try fetchReplyContexts(db, conversationId: conversationId, messages: Array(messages))
        return messages.map { message in
            MessageRow(
                message: message,
                attachments: attachments[message.id ?? 0] ?? [],
                reactions: reactions[message.id ?? 0] ?? [],
                replyTo: replies[message.id ?? 0])
        }
    }

    /// Finds, for the messages that answer another, the message answered. A room names messages by the id it gave them
    /// and a one-to-one chat by the id they were sent with, so that is the id tried first.
    private static func fetchReplyContexts(
        _ db: Database, conversationId: Int64, messages: [Message]
    ) throws -> [Int64: ReplyContext] {
        let wanted = Set(messages.compactMap(\.replyToStanzaId))
        guard !wanted.isEmpty else { return [:] }
        let isGroup = try Conversation.fetchOne(db, key: conversationId)?.kind == .groupchat
        // Two lookups instead of one with OR, so that each can use its own (conversationId, …) index.
        let wantedIds = Array(wanted)
        let candidates =
            try Message
                .filter(Column("conversationId") == conversationId && wantedIds.contains(Column("stanzaId")))
                .fetchAll(db)
            + Message
                .filter(Column("conversationId") == conversationId && wantedIds.contains(Column("serverId")))
                .fetchAll(db)
        var byStanzaId: [String: Message] = [:]
        var byServerId: [String: Message] = [:]
        for candidate in candidates {
            byStanzaId[candidate.stanzaId] = candidate
            if let serverId = candidate.serverId { byServerId[serverId] = candidate }
        }
        let files = Set(
            try Attachment.filter(candidates.compactMap(\.id).contains(Column("messageId"))).fetchAll(db).map(\.messageId))

        var contexts: [Int64: ReplyContext] = [:]
        for message in messages {
            guard let id = message.id, let wantedId = message.replyToStanzaId else { continue }
            let target = isGroup ? byServerId[wantedId] ?? byStanzaId[wantedId] : byStanzaId[wantedId] ?? byServerId[wantedId]
            if let target {
                contexts[id] = ReplyContext(
                    targetMessageId: target.id, isFromMe: target.direction == .outgoing,
                    author: target.senderNick ?? target.senderJid,
                    text: target.isRetracted || target.decryptionFailed
                        ? "" : MessageText.summary(String(target.body.prefix(ReplyContext.maxTextLength))),
                    isRetracted: target.isRetracted, hasAttachment: files.contains(target.id ?? 0))
            } else {
                let quote = message.replyQuote.map(ReplyFallback.parse(quote:))
                contexts[id] = ReplyContext(author: quote?.author, text: quote?.text ?? "")
            }
        }
        return contexts
    }

    private static func fetchReactionSummaries(_ db: Database, messageIds: [Int64], myKey: String) throws -> [Int64: [ReactionSummary]] {
        guard !messageIds.isEmpty else { return [:] }
        let records = try ReactionRecord.filter(messageIds.contains(Column("messageId")) && Column("emoji") != "").fetchAll(db)
        return Dictionary(grouping: records, by: \.messageId)
            .mapValues { ReactionSummary.aggregate($0, myKey: myKey) }
    }
}
