import Foundation
import GRDB

extension ChatStore {
    /// Every file of a message that is on this device, with the size it takes on disk. A file that is not on disk
    /// any more is left out. The sizes are read after the database, so that does not wait for the disk.
    public func storedFiles(in files: AttachmentFiles) async throws -> [StoredFile] {
        // Rows are not `Sendable`: they are turned into plain values inside the read, so it stays a real async read.
        struct Stored: Sendable {
            var id: Int64
            var messageId: Int64
            var conversationId: Int64
            var url: String
            var localPath: String
            var mimeType: String?
            var fileName: String?
            var sentAt: Date
            var direction: MessageDirection
            var status: MessageStatus
        }
        let rows: [Stored] = try await database.writer.read { db in
            let fetched = try Row.fetchAll(db, sql: """
                SELECT attachment.id AS id, attachment.messageId AS messageId, attachment.url AS url,
                       attachment.localPath AS localPath, attachment.mimeType AS mimeType,
                       attachment.fileName AS fileName, message.conversationId AS conversationId,
                       message.sentAt AS sentAt, message.direction AS direction, message.status AS status
                FROM attachment JOIN message ON message.id = attachment.messageId
                WHERE attachment.localPath IS NOT NULL
                """)
            return fetched.map { row in
                Stored(
                    id: row["id"], messageId: row["messageId"], conversationId: row["conversationId"],
                    url: row["url"], localPath: row["localPath"], mimeType: row["mimeType"],
                    fileName: row["fileName"], sentAt: row["sentAt"], direction: row["direction"],
                    status: row["status"])
            }
        }
        var result: [StoredFile] = []
        result.reserveCapacity(rows.count)
        for row in rows {
            guard let bytes = files.size(of: row.localPath) else { continue }
            result.append(
                StoredFile(
                    id: row.id, messageId: row.messageId, conversationId: row.conversationId,
                    localPath: row.localPath, kind: AttachmentKind(mimeType: row.mimeType, fileName: row.fileName),
                    bytes: bytes, sentAt: row.sentAt, isOutgoing: row.direction == .outgoing,
                    isProtected: Self.mustKeepFile(url: row.url, status: row.status)))
        }
        return result
    }

    /// Takes the files of these attachments off the device: the attachments stay, marked as freed, so they are not
    /// fetched again by themselves. An attachment that is not safe to free is skipped even when it is listed (see
    /// `mustKeepFile`). Returns the names of the files nothing refers to any more; the caller deletes them, after this
    /// has been saved, so a crash in between leaves stray files for the startup sweep and never a dangling name.
    public func freeLocalFiles(attachmentIds: [Int64], now: Date = Date()) async throws -> [String] {
        guard !attachmentIds.isEmpty else { return [] }
        return try await database.writer.write { db in
            var freed = Set<String>()
            var start = 0
            while start < attachmentIds.count {
                let chunk = Array(attachmentIds[start..<min(start + 400, attachmentIds.count)])
                start += chunk.count
                let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT attachment.id AS id, attachment.localPath AS localPath
                        FROM attachment JOIN message ON message.id = attachment.messageId
                        WHERE attachment.id IN (\(marks)) AND attachment.localPath IS NOT NULL
                          AND attachment.url <> '' AND message.status NOT IN ('pending', 'failed')
                        """,
                    arguments: StatementArguments(chunk))
                for row in rows {
                    let id: Int64 = row["id"]
                    let localPath: String = row["localPath"]
                    try db.execute(
                        sql: "UPDATE attachment SET localPath = NULL, freedAt = ? WHERE id = ?", arguments: [now, id])
                    freed.insert((localPath as NSString).lastPathComponent)
                }
            }
            guard !freed.isEmpty else { return [] }
            let stillUsed = try String.fetchAll(db, sql: "SELECT localPath FROM attachment WHERE localPath IS NOT NULL")
                .map { ($0 as NSString).lastPathComponent }
            return freed.subtracting(stillUsed).sorted()
        }
    }

    /// What the stored link previews take.
    public func linkPreviewTotals() async throws -> StorageTotals {
        try await database.writer.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) AS count,
                           COALESCE(SUM(LENGTH(url) + COALESCE(LENGTH(title), 0) + COALESCE(LENGTH(summary), 0)
                                        + COALESCE(LENGTH(siteName), 0) + COALESCE(LENGTH(imageData), 0)), 0) AS bytes
                    FROM link_preview
                    """)
            else { return .zero }
            let count: Int = row["count"]
            let bytes: Int64 = row["bytes"]
            return StorageTotals(count: count, bytes: bytes)
        }
    }

    /// A file that is the only copy of something still to be sent, or that a retry needs, must not be freed: the
    /// attachment has no address yet, or its message has not been sent (or failed to be).
    static func mustKeepFile(url: String, status: MessageStatus) -> Bool {
        url.isEmpty || status == .pending || status == .failed
    }
}
