import Foundation
import GRDB

public enum MessageActionKind: String, Codable, Sendable, DatabaseValueConvertible {
    /// The text of a sent message was changed (XEP-0308).
    case correction
    /// A sent message was taken back (XEP-0424).
    case retraction
}

/// A change to a message we sent that still has to reach the other side.
public struct MessageAction: Codable, Sendable, Equatable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "message_action"

    public var id: Int64?
    public var messageId: Int64
    public var kind: MessageActionKind
    /// The id of the stanza that carries the action.
    public var stanzaId: String
    /// The new text of a correction.
    public var body: String?
    public var createdAt: Date

    public init(
        id: Int64? = nil, messageId: Int64, kind: MessageActionKind, stanzaId: String, body: String? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.messageId = messageId
        self.kind = kind
        self.stanzaId = stanzaId
        self.body = body
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// A `MessageAction` with the details of the message it changes, to build its stanza.
public struct PendingMessageAction: Sendable, Equatable {
    public var action: MessageAction
    public var conversationJid: String
    public var conversationKind: ConversationKind
    /// The id the message was sent with.
    public var targetStanzaId: String
    /// The id the room or archive gave it. A retraction in a room refers to this one.
    public var targetServerId: String?
    /// The message was sent encrypted, so its correction must be as well.
    public var targetIsEncrypted: Bool
}

public enum MessageActionError: Error, Equatable, Sendable {
    case notFound
    /// The message cannot be changed (not ours, taken back, failed, or not plain text).
    case notAllowed
    case emptyBody
}

/// What taking a message back did to what is stored.
public enum RetractionResult: Sendable, Equatable {
    /// `removedFiles` are the names of the files of its attachments, which are no longer needed.
    case retracted(messageId: Int64, removedFiles: [String])
    /// There was no such message, it was not the sender's to take back, or it was already gone.
    case ignored
}

extension MessageRow {
    /// Only our own text can be corrected (XEP-0308): a file keeps its place, and one that failed is retried instead.
    public var canEdit: Bool {
        message.direction == .outgoing && !message.isRetracted && message.status != .failed
            && !message.decryptionFailed && attachments.isEmpty
    }

    public var canRetract: Bool {
        message.direction == .outgoing && !message.isRetracted
    }

    /// The only message offered for editing: the last one we sent, as in other clients. Earlier ones stay as they are.
    public static func editableMessageId(in rows: [MessageRow]) -> Int64? {
        guard let last = rows.last(where: { $0.message.direction == .outgoing && !$0.message.isRetracted }),
              last.canEdit
        else { return nil }
        return last.message.id
    }
}

extension ChatStore {
    // MARK: Changes to sent messages

    /// The text a message still waiting to be sent has now. `nil` when it is gone or no longer waiting: the user may
    /// have deleted or edited it while the outbox was busy (uploading a file, fetching keys), so the sender asks again
    /// right before it writes the stanza.
    public func pendingBody(messageId: Int64) async throws -> String? {
        try await database.writer.read { db in
            guard let message = try Message.fetchOne(db, key: messageId), message.status == .pending else { return nil }
            return message.body
        }
    }

    /// Changes the text of a message we sent. One still waiting to be sent just gets the new text; for the others a
    /// correction is queued to tell the other side.
    public func editOutgoing(messageId: Int64, body: String, now: Date = Date()) async throws {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw MessageActionError.emptyBody }
        try await database.writer.write { db in
            guard var message = try Message.fetchOne(db, key: messageId) else { throw MessageActionError.notFound }
            guard message.direction == .outgoing, !message.isRetracted, message.status != .failed,
                  !message.decryptionFailed,
                  try Attachment.filter(Column("messageId") == messageId).fetchCount(db) == 0
            else { throw MessageActionError.notAllowed }
            if message.body == text { return }

            message.body = text
            if message.status == .pending {
                try message.update(db)
                return
            }
            message.editedAt = now
            try message.update(db)

            // Only the last text counts, so a correction still waiting is replaced, under a new id.
            try db.execute(
                sql: "DELETE FROM message_action WHERE messageId = ? AND kind = ?",
                arguments: [messageId, MessageActionKind.correction])
            var action = MessageAction(
                messageId: messageId, kind: .correction, stanzaId: UUID().uuidString, body: text, createdAt: now)
            try action.insert(db)
            try Self.recordCorrection(
                db, messageId: messageId, stanzaId: action.stanzaId, serverId: nil, senderJid: message.senderJid)
        }
    }

    /// Takes back a message we sent. One that never left is simply removed. Returns the files that are no longer needed.
    @discardableResult
    public func retractOutgoing(messageId: Int64, now: Date = Date()) async throws -> [String] {
        try await database.writer.write { db in
            guard let message = try Message.fetchOne(db, key: messageId) else { throw MessageActionError.notFound }
            guard message.direction == .outgoing, !message.isRetracted else { throw MessageActionError.notAllowed }

            if message.status == .pending || message.status == .failed {
                let files = try Attachment.filter(Column("messageId") == messageId).fetchAll(db).compactMap(\.localPath)
                try message.delete(db)
                try Self.repairLastMessage(db, conversationId: message.conversationId)
                return files
            }

            let files = try Self.retract(db, message: message).files
            var action = MessageAction(
                messageId: messageId, kind: .retraction, stanzaId: UUID().uuidString, createdAt: now)
            try action.insert(db)
            return files
        }
    }

    /// Edits and deletions that still have to be sent, in the order they were made.
    public func pendingActions(accountId: Int64) async throws -> [PendingMessageAction] {
        try await database.writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT message_action.*, conversation.jid AS conversationJid, conversation.kind AS conversationKind,
                       message.stanzaId AS targetStanzaId, message.serverId AS targetServerId,
                       message.isEncrypted AS targetIsEncrypted
                FROM message_action
                JOIN message ON message.id = message_action.messageId
                JOIN conversation ON conversation.id = message.conversationId
                WHERE conversation.accountId = ?
                ORDER BY message_action.createdAt, message_action.id
                """, arguments: [accountId])
            return try rows.map { row in
                PendingMessageAction(
                    action: try MessageAction(row: row),
                    conversationJid: row["conversationJid"],
                    conversationKind: row["conversationKind"],
                    targetStanzaId: row["targetStanzaId"],
                    targetServerId: row["targetServerId"],
                    targetIsEncrypted: row["targetIsEncrypted"])
            }
        }
    }

    /// Forgets an action once it was handed to the server (or can never be sent).
    public func completeAction(id: Int64) async throws {
        try await database.writer.write { db in
            try db.execute(sql: "DELETE FROM message_action WHERE id = ?", arguments: [id])
        }
    }

    // MARK: Retraction by others (XEP-0424, XEP-0425)

    /// Applies a retraction announced by the sender of a message or, with `senderJid == nil`, by a room's moderator.
    /// `targetId` is the id the sender gave the message, or the one the room assigned (always so for moderation).
    /// In a room, a sender known by an `OccupantKey` may take back only what carries that same occupant id; anybody
    /// known only by nickname may take back only messages stored without one, as a nickname can be taken over.
    public func applyRetraction(
        accountId: Int64, conversationJid: String, targetId: String, senderJid: String?
    ) async throws -> RetractionResult {
        try await database.writer.write { db in
            let message: Message?
            if let senderJid {
                let occupantId = OccupantKey.id(in: senderJid)
                message = try Message.fetchOne(db, sql: """
                    SELECT message.* FROM message
                    JOIN conversation ON conversation.id = message.conversationId
                    WHERE conversation.accountId = ? AND conversation.jid = ?
                      AND (message.stanzaId = ? OR message.serverId = ?)
                      AND (CASE WHEN ? IS NOT NULL THEN message.occupantId = ?
                                ELSE message.senderJid = ? AND message.occupantId IS NULL END)
                    ORDER BY message.id DESC LIMIT 1
                    """, arguments: [accountId, conversationJid, targetId, targetId, occupantId, occupantId, senderJid])
            } else {
                message = try Message.fetchOne(db, sql: """
                    SELECT message.* FROM message
                    JOIN conversation ON conversation.id = message.conversationId
                    WHERE conversation.accountId = ? AND conversation.jid = ? AND message.serverId = ?
                    LIMIT 1
                    """, arguments: [accountId, conversationJid, targetId])
            }
            guard let message, !message.isRetracted else { return .ignored }
            let result = try Self.retract(db, message: message)
            return .retracted(messageId: message.id!, removedFiles: result.files)
        }
    }

    // MARK: Helpers

    /// Empties a message and marks it taken back, dropping what hangs from it. Returns it and the file names of its
    /// attachments.
    static func retract(_ db: Database, message: Message) throws -> (message: Message, files: [String]) {
        guard let id = message.id, !message.isRetracted else { return (message, []) }
        var message = message
        let files = try Attachment.filter(Column("messageId") == id).fetchAll(db).compactMap(\.localPath)
        try db.execute(sql: "DELETE FROM attachment WHERE messageId = ?", arguments: [id])
        try db.execute(sql: "DELETE FROM reaction WHERE messageId = ?", arguments: [id])
        try db.execute(sql: "DELETE FROM message_action WHERE messageId = ?", arguments: [id])

        // A message among the newest incoming ones may still have been counted as unread.
        if message.direction == .incoming {
            try db.execute(sql: """
                UPDATE conversation SET unreadCount = unreadCount - 1
                WHERE id = ? AND unreadCount > 0 AND unreadCount >= (
                    SELECT COUNT(*) FROM message
                    WHERE conversationId = ? AND direction = 'incoming' AND isRetracted = 0
                      AND (sentAt > ? OR (sentAt = ? AND id >= ?)))
                """, arguments: [message.conversationId, message.conversationId, message.sentAt, message.sentAt, id])
        }

        message.body = ""
        message.isRetracted = true
        message.decryptionFailed = false
        try message.update(db)
        return (message, files)
    }

    /// Applies the correction `incoming` brings to a stored message. Returns `nil` when there is nothing to correct,
    /// so the text is stored as a message of its own.
    static func applyCorrection(
        _ db: Database, incoming: IncomingMessage, replaces: String, conversationId: Int64
    ) throws -> IngestResult? {
        guard var original = try Message
            .filter(Column("conversationId") == conversationId
                    && Column("stanzaId") == replaces
                    && Column("senderJid") == incoming.senderJid
                    && Column("direction") == incoming.direction)
            .fetchOne(db),
            // The nickname alone does not say who wrote a room message that the room labelled with an occupant id.
            original.occupantId == nil || original.occupantId == incoming.occupantId,
            let id = original.id,
            try Attachment.filter(Column("messageId") == id).fetchCount(db) == 0
        else { return nil }

        // A message taken back stays so; plain text never replaces encrypted text, or whoever sits in the middle could
        // rewrite what was said; and an older version (a replay from the archive) never replaces a newer one.
        if original.isRetracted || (original.isEncrypted && !incoming.isEncrypted)
            || incoming.sentAt < (original.editedAt ?? original.sentAt) {
            return .duplicate(original)
        }
        original.body = incoming.body
        original.editedAt = incoming.sentAt
        original.decryptionFailed = false
        original.isEncrypted = original.isEncrypted || incoming.isEncrypted
        try original.update(db)
        try recordCorrection(
            db, messageId: id, stanzaId: incoming.stanzaId, serverId: incoming.serverId, senderJid: incoming.senderJid)
        return .corrected(original)
    }

    static func recordCorrection(
        _ db: Database, messageId: Int64, stanzaId: String, serverId: String?, senderJid: String
    ) throws {
        try db.execute(
            sql: "INSERT INTO message_correction (messageId, stanzaId, serverId, senderJid) VALUES (?, ?, ?, ?)",
            arguments: [messageId, stanzaId, serverId, senderJid])
    }

    /// The message a correction that was applied before belongs to, if this is a copy of one.
    static func knownCorrection(
        _ db: Database, conversationId: Int64, serverId: String?, stanzaId: String, senderJid: String
    ) throws -> Message? {
        try Message.fetchOne(db, sql: """
            SELECT message.* FROM message_correction
            JOIN message ON message.id = message_correction.messageId
            WHERE message.conversationId = ?
              AND ((? IS NOT NULL AND message_correction.serverId = ?)
                   OR (message_correction.stanzaId = ? AND message_correction.senderJid = ?))
            LIMIT 1
            """, arguments: [conversationId, serverId, serverId, stanzaId, senderJid])
    }

    /// Points the conversation at its newest message again after one was removed.
    private static func repairLastMessage(_ db: Database, conversationId: Int64) throws {
        let newest = try Message
            .filter(Column("conversationId") == conversationId)
            .order(Column("sentAt").desc, Column("id").desc)
            .fetchOne(db)
        try db.execute(
            sql: "UPDATE conversation SET lastMessageId = ?, lastActivityAt = COALESCE(?, createdAt) WHERE id = ?",
            arguments: [newest?.id, newest?.sentAt, conversationId])
    }
}
