import Foundation
import GRDB

/// An outgoing message waiting to be sent, with what is needed to build its stanza.
public struct OutgoingItem: Sendable, Equatable {
    public var message: Message
    public var conversationJid: String
    public var kind: ConversationKind
    public var attachments: [Attachment]

    public init(message: Message, conversationJid: String, kind: ConversationKind, attachments: [Attachment] = []) {
        self.message = message
        self.conversationJid = conversationJid
        self.kind = kind
        self.attachments = attachments
    }
}

/// The newest incoming message a `displayed` marker (XEP-0333) should refer to.
public struct ReadMarker: Sendable, Equatable {
    public var conversationJid: String
    public var stanzaId: String

    public init(conversationJid: String, stanzaId: String) {
        self.conversationJid = conversationJid
        self.stanzaId = stanzaId
    }
}

extension ChatStore {
    // MARK: Outbox

    /// Outgoing messages not yet handed to the server, in the order they were written.
    public func pendingOutgoingItems(accountId: Int64) async throws -> [OutgoingItem] {
        try await database.writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT message.*, conversation.jid AS conversationJid, conversation.kind AS conversationKind
                FROM message INDEXED BY message_pending
                CROSS JOIN conversation ON conversation.id = message.conversationId
                WHERE conversation.accountId = ? AND message.direction = 'outgoing' AND message.status = 'pending'
                ORDER BY message.sentAt, message.id
                """, arguments: [accountId])
            return try rows.map { row in
                let message = try Message(row: row)
                let attachments = try Attachment.filter(Column("messageId") == message.id).fetchAll(db)
                return OutgoingItem(
                    message: message, conversationJid: row["conversationJid"], kind: row["conversationKind"],
                    attachments: attachments)
            }
        }
    }

    /// Applies a delivery receipt or marker from the peer. `displayed` also covers every older message
    /// of the conversation we sent, since the peer's user read them by reading this one.
    @discardableResult
    public func applyDeliveryStatus(
        accountId: Int64, conversationJid: String, stanzaId: String, status: MessageStatus
    ) async throws -> Bool {
        try await database.writer.write { db in
            guard var message = try Message.fetchOne(db, sql: """
                SELECT message.* FROM message
                JOIN conversation ON conversation.id = message.conversationId
                WHERE conversation.accountId = ? AND conversation.jid = ?
                  AND message.direction = 'outgoing' AND message.stanzaId = ?
                ORDER BY message.id DESC LIMIT 1
                """, arguments: [accountId, conversationJid, stanzaId])
            else { return false }

            var changed = false
            if message.status.canTransition(to: status) {
                message.status = status
                try message.update(db, columns: [Column("status")])
                changed = true
            }
            if status == .displayed {
                try db.execute(sql: """
                    UPDATE message SET status = 'displayed'
                    WHERE conversationId = ? AND direction = 'outgoing' AND status IN ('sent', 'delivered')
                      AND (sentAt < ? OR (sentAt = ? AND id < ?))
                    """, arguments: [message.conversationId, message.sentAt, message.sentAt, message.id])
                changed = changed || db.changesCount > 0
            }
            return changed
        }
    }

    // MARK: Read state

    /// Clears the unread counter and returns what to report as displayed to the sender, or `nil`
    /// when there was nothing unread or the sender did not ask for markers.
    public func acknowledgeRead(conversationId: Int64) async throws -> ReadMarker? {
        try await database.writer.write { db in
            guard let conversation = try Conversation.fetchOne(db, key: conversationId), conversation.unreadCount > 0 else {
                return nil
            }
            try db.execute(sql: "UPDATE conversation SET unreadCount = 0 WHERE id = ?", arguments: [conversationId])
            guard conversation.kind == .chat,
                let stanzaId = try String.fetchOne(db, sql: """
                    SELECT stanzaId FROM message
                    WHERE conversationId = ? AND direction = 'incoming' AND isMarkable = 1
                    ORDER BY sentAt DESC, id DESC LIMIT 1
                    """, arguments: [conversationId])
            else { return nil }
            return ReadMarker(conversationJid: conversation.jid, stanzaId: stanzaId)
        }
    }

    // MARK: Attachments

    /// Records where an uploaded file can be fetched and, for a file sent encrypted, the key to open it.
    public func setAttachmentUploaded(id: Int64, url: String, secret: Data?) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE attachment SET url = ?, encryptionSecret = ? WHERE id = ?", arguments: [url, secret, id])
        }
    }

    /// Records that the file is on this device, named relative to the attachments directory. A file that is back on
    /// the device is no longer a freed one.
    public func setAttachmentLocalPath(id: Int64, localPath: String?) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE attachment SET localPath = ?, freedAt = CASE WHEN ? IS NULL THEN freedAt ELSE NULL END WHERE id = ?",
                arguments: [localPath, localPath, id])
        }
    }

    /// The names of every file some attachment still points at, in any account.
    public func referencedFileNames() async throws -> Set<String> {
        try await database.writer.read { db in
            let paths = try String.fetchAll(db, sql: "SELECT localPath FROM attachment WHERE localPath IS NOT NULL")
            return Set(paths.map { ($0 as NSString).lastPathComponent })
        }
    }

    // MARK: Archive synchronisation (XEP-0313)

    public func archiveAnchor(accountId: Int64) async throws -> String? {
        try await database.writer.read { db in
            try String.fetchOne(db, sql: "SELECT lastArchiveId FROM mam_sync WHERE accountId = ?", arguments: [accountId])
        }
    }

    public func setArchiveAnchor(accountId: Int64, id: String, now: Date = Date()) async throws {
        try await database.writer.write { db in
            try db.execute(sql: """
                INSERT INTO mam_sync (accountId, lastArchiveId, updatedAt) VALUES (?, ?, ?)
                ON CONFLICT(accountId) DO UPDATE SET lastArchiveId = excluded.lastArchiveId, updatedAt = excluded.updatedAt
                """, arguments: [accountId, id, now])
        }
    }

    public func clearArchiveAnchor(accountId: Int64) async throws {
        try await database.writer.write { db in
            try db.execute(sql: "DELETE FROM mam_sync WHERE accountId = ?", arguments: [accountId])
        }
    }

    /// Archive id of the oldest stored message of the conversation, where "earlier history" paging starts.
    public func oldestArchiveId(accountId: Int64, conversationJid: String) async throws -> String? {
        try await archiveId(accountId: accountId, conversationJid: conversationJid, newest: false)
    }

    /// Archive id of the newest stored message of the conversation, where catching up on a room's history starts.
    public func newestArchiveId(accountId: Int64, conversationJid: String) async throws -> String? {
        try await archiveId(accountId: accountId, conversationJid: conversationJid, newest: true)
    }

    private func archiveId(accountId: Int64, conversationJid: String, newest: Bool) async throws -> String? {
        try await database.writer.read { db in
            try String.fetchOne(db, sql: """
                SELECT message.serverId FROM message
                JOIN conversation ON conversation.id = message.conversationId
                WHERE conversation.accountId = ? AND conversation.jid = ? AND message.serverId IS NOT NULL
                ORDER BY \(newest ? "message.sentAt DESC, message.id DESC" : "message.sentAt, message.id") LIMIT 1
                """, arguments: [accountId, conversationJid])
        }
    }
}
