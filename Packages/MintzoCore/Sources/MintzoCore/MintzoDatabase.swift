import Foundation
import GRDB

/// SQLite database access (GRDB). The file lives in the container the app shares with its notification extension
/// when the app is signed with the App Group; both processes open it through a `DatabasePool` (WAL mode).
public final class MintzoDatabase: Sendable {
    let writer: any DatabaseWriter

    /// Who opens the database: the app owns the schema; the extension only uses what the app has made.
    public enum Role: Sendable {
        case app
        case appExtension
    }

    public enum OpenFailure: Error, Equatable {
        /// The app has not created the database yet (nobody has signed in).
        case missing
        /// The app has not migrated the database to the schema this build expects.
        case needsMigration
    }

    private init(writer: any DatabaseWriter, migrating: Bool = true) throws {
        self.writer = writer
        if migrating { try Self.migrator.migrate(writer) }
    }

    public static func inMemory() throws -> MintzoDatabase {
        try MintzoDatabase(writer: DatabaseQueue())
    }

    public static func open(at url: URL, role: Role = .app) throws -> MintzoDatabase {
        if role == .appExtension {
            // An extension has little time and memory: it never creates or upgrades what the app owns.
            guard FileManager.default.fileExists(atPath: url.path) else { throw OpenFailure.missing }
        } else {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        // The app and the extension write to the same file: see `suspendAll()`.
        configuration.observesSuspensionNotifications = true
        configuration.prepareDatabase { db in
            // A burst of writes (history catch-up) must not leave a multi-megabyte write-ahead log behind.
            try db.execute(sql: "PRAGMA journal_size_limit = 4194304")
        }
        let pool = try DatabasePool(path: url.path, configuration: configuration)
        let database = try MintzoDatabase(writer: pool, migrating: role == .app)
        switch role {
        case .app:
            // Refreshes the planner's statistics where the data changed a lot since the last run; cheap when nothing did.
            try database.writer.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA optimize") }
        case .appExtension:
            guard try pool.read({ db in try migrator.hasCompletedMigrations(db) }) else { throw OpenFailure.needsMigration }
        }
        return database
    }

    /// iOS kills a suspended process that holds a lock on a database or any other file in a shared container
    /// (0xDEAD10CC). After this, the databases of the process take no new locks and fail with an interruption until
    /// `resumeAll()`, and the `ProcessLock`s still held are let go of. Returns how many of those there were.
    @discardableResult
    public static func suspendAll() -> Int {
        NotificationCenter.default.post(name: Database.suspendNotification, object: nil)
        return ProcessLock.releaseAllHeld()
    }

    public static func resumeAll() {
        NotificationCenter.default.post(name: Database.resumeNotification, object: nil)
    }

    /// Whether `error` is only the database being suspended; what failed can be tried again after `resumeAll()`.
    public static func isSuspension(_ error: Error) -> Bool {
        guard let error = error as? DatabaseError else { return false }
        return error.resultCode == .SQLITE_INTERRUPT || error.resultCode == .SQLITE_ABORT
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_initial") { db in
            try db.create(table: "account") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("jid", .text).notNull().unique()
                t.column("displayName", .text)
                t.column("isEnabled", .boolean).notNull().defaults(to: true)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "conversation") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("jid", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("title", .text)
                t.column("subject", .text)
                t.column("avatarHash", .text)
                t.column("isPinned", .boolean).notNull().defaults(to: false)
                t.column("mutedUntil", .datetime)
                t.column("unreadCount", .integer).notNull().defaults(to: 0)
                t.column("lastMessageId", .integer)
                t.column("lastActivityAt", .datetime).notNull()
                t.column("omemoEnabled", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["accountId", "jid"])
            }

            try db.create(table: "message") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("conversationId", .integer).notNull().references("conversation", onDelete: .cascade)
                t.column("stanzaId", .text).notNull()
                t.column("serverId", .text)
                t.column("senderJid", .text).notNull()
                t.column("senderNick", .text)
                t.column("direction", .text).notNull()
                t.column("body", .text).notNull()
                t.column("sentAt", .datetime).notNull()
                t.column("status", .text).notNull()
                t.column("isEncrypted", .boolean).notNull().defaults(to: false)
                t.column("replyToStanzaId", .text)
                t.column("editedAt", .datetime)
                t.column("isRetracted", .boolean).notNull().defaults(to: false)
            }
            try db.create(index: "message_on_conversation_sentAt", on: "message", columns: ["conversationId", "sentAt"])
            try db.create(index: "message_on_conversation_stanzaId", on: "message", columns: ["conversationId", "stanzaId"])
            try db.execute(sql: """
                CREATE UNIQUE INDEX message_unique_serverId
                ON message(conversationId, serverId) WHERE serverId IS NOT NULL
                """)

            try db.create(table: "attachment") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("messageId", .integer).notNull().indexed().references("message", onDelete: .cascade)
                t.column("url", .text).notNull()
                t.column("localPath", .text)
                t.column("mimeType", .text)
                t.column("fileName", .text)
                t.column("byteSize", .integer)
                t.column("width", .integer)
                t.column("height", .integer)
                t.column("durationMs", .integer)
                t.column("encryptionSecret", .blob)
            }

            try db.create(table: "reaction") { t in
                t.column("messageId", .integer).notNull().references("message", onDelete: .cascade)
                t.column("senderKey", .text).notNull()
                t.column("emoji", .text).notNull()
                t.column("reactedAt", .datetime).notNull()
                t.primaryKey(["messageId", "senderKey", "emoji"])
            }

            try db.create(virtualTable: "message_ft", using: FTS5()) { t in
                t.synchronize(withTable: "message")
                t.tokenizer = .unicode61()
                t.column("body")
            }
        }

        migrator.registerMigration("v2_contacts") { db in
            try db.create(table: "contact") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("jid", .text).notNull()
                t.column("name", .text)
                t.column("subscription", .text).notNull().defaults(to: "none")
                t.column("ask", .boolean).notNull().defaults(to: false)
                t.column("groupsJSON", .text).notNull().defaults(to: "[]")
                t.column("updatedAt", .datetime).notNull()
                t.primaryKey(["accountId", "jid"])
            }
        }

        migrator.registerMigration("v3_message_sync") { db in
            // Only markable messages (XEP-0333) can be answered with a `displayed` marker.
            try db.alter(table: "message") { t in
                t.add(column: "isMarkable", .boolean).notNull().defaults(to: false)
            }
            // Position in the server archive (XEP-0313) up to which history has been downloaded.
            try db.create(table: "mam_sync") { t in
                t.column("accountId", .integer).notNull().primaryKey().references("account", onDelete: .cascade)
                t.column("lastArchiveId", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
        }

        migrator.registerMigration("v4_decryption_failed") { db in
            try db.alter(table: "message") { t in
                t.add(column: "decryptionFailed", .boolean).notNull().defaults(to: false)
            }
        }

        migrator.registerMigration("v5_omemo") { db in
            try db.alter(table: "conversation") { t in
                t.add(column: "omemoPinned", .boolean).notNull().defaults(to: false)
            }
            try db.alter(table: "message") { t in
                t.add(column: "sendError", .text)
            }
            try db.create(table: "omemo_account") { t in
                t.column("accountId", .integer).notNull().primaryKey().references("account", onDelete: .cascade)
                t.column("registrationId", .integer).notNull()
                t.column("identityKeyPair", .blob).notNull()
            }
            try db.create(table: "omemo_identity") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("deviceId", .integer).notNull()
                t.column("publicKey", .blob).notNull()
                t.column("status", .integer).notNull()
                t.column("isOwn", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.primaryKey(["accountId", "name", "deviceId"])
            }
            try db.create(table: "omemo_session") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("deviceId", .integer).notNull()
                t.column("record", .blob).notNull()
                t.primaryKey(["accountId", "name", "deviceId"])
            }
            try db.create(table: "omemo_prekey") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("id", .integer).notNull()
                t.column("record", .blob).notNull()
                t.primaryKey(["accountId", "id"])
            }
            try db.create(table: "omemo_signed_prekey") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("id", .integer).notNull()
                t.column("record", .blob).notNull()
                t.primaryKey(["accountId", "id"])
            }
        }

        migrator.registerMigration("v6_rooms") { db in
            try db.create(table: "room") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("jid", .text).notNull()
                t.column("nickname", .text).notNull()
                t.column("password", .text)
                t.column("name", .text)
                t.column("autojoin", .boolean).notNull().defaults(to: true)
                t.column("isBookmarked", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.primaryKey(["accountId", "jid"])
            }
            try db.create(table: "room_invitation") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("roomJid", .text).notNull()
                t.column("inviter", .text)
                t.column("reason", .text)
                t.column("password", .text)
                t.column("receivedAt", .datetime).notNull()
                t.primaryKey(["accountId", "roomJid"])
            }
        }

        migrator.registerMigration("v7_call_log") { db in
            try db.create(table: "call_log") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("sid", .text).notNull()
                t.column("peerJid", .text).notNull()
                t.column("direction", .text).notNull()
                t.column("media", .text).notNull()
                t.column("outcome", .text).notNull()
                t.column("startedAt", .datetime).notNull()
                t.column("connectedAt", .datetime)
                t.column("endedAt", .datetime).notNull()
                t.primaryKey(["accountId", "sid"])
            }
            try db.create(index: "call_log_by_end", on: "call_log", columns: ["accountId", "endedAt"])
        }

        migrator.registerMigration("v8_avatar") { db in
            try db.create(table: "avatar") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("jid", .text).notNull()
                t.column("hash", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.primaryKey(["accountId", "jid"])
            }
            try db.create(index: "avatar_by_hash", on: "avatar", columns: ["hash"])
        }

        migrator.registerMigration("v9_room_member") { db in
            try db.create(table: "room_member") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("roomJid", .text).notNull()
                t.column("nick", .text).notNull()
                t.column("realJid", .text).notNull()
                t.column("seenAt", .datetime).notNull()
                t.primaryKey(["accountId", "roomJid", "nick"])
            }
        }

        migrator.registerMigration("v10_message_action") { db in
            // Edits and deletions of sent messages that still have to reach the other side (XEP-0308, XEP-0424).
            // `stanzaId` is the id of the stanza that carries the action, so a retry reuses it.
            try db.create(table: "message_action") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("messageId", .integer).notNull().indexed().references("message", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("stanzaId", .text).notNull()
                t.column("body", .text)
                t.column("createdAt", .datetime).notNull()
            }
            // The corrections already applied, so a copy from the archive, a carbon or a reflection is recognised and
            // does not turn into a message of its own (an encrypted one cannot even be decrypted twice).
            try db.create(table: "message_correction") { t in
                t.column("messageId", .integer).notNull().indexed().references("message", onDelete: .cascade)
                t.column("stanzaId", .text).notNull().indexed()
                t.column("serverId", .text).indexed()
                t.column("senderJid", .text).notNull()
            }
        }

        migrator.registerMigration("v11_reply") { db in
            // The author of the message answered (only for what we send) and the compatibility quote (XEP-0461, XEP-0428).
            try db.alter(table: "message") { t in
                t.add(column: "replyToJid", .text)
                t.add(column: "replyQuote", .text)
            }
        }

        migrator.registerMigration("v12_draft") { db in
            // Text typed in a conversation and not sent yet.
            try db.alter(table: "conversation") { t in
                t.add(column: "draft", .text)
            }
        }

        migrator.registerMigration("v13_peer_name") { db in
            // The name people publish for themselves (XEP-0172 nickname, vCard), for contacts the roster doesn't name.
            try db.create(table: "peer_name") { t in
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.column("jid", .text).notNull()
                t.column("name", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.primaryKey(["accountId", "jid"])
            }
        }

        migrator.registerMigration("v14_omemo_device_activity") { db in
            // What tells one device from another: when it last wrote to us and from which client (the resource).
            try db.alter(table: "omemo_identity") { t in
                t.add(column: "lastSeenAt", .datetime)
                t.add(column: "lastResource", .text)
            }
        }

        migrator.registerMigration("v15_query_indexes") { db in
            // Only a handful of outgoing messages wait to be sent or to be read, so these index just those rows:
            // the outbox and the "displayed" marker no longer walk the whole history of a chat.
            try db.execute(sql: """
                CREATE INDEX message_pending ON message(sentAt, id)
                WHERE direction = 'outgoing' AND status = 'pending'
                """)
            try db.execute(sql: """
                CREATE INDEX message_awaiting_marker ON message(conversationId, sentAt, id)
                WHERE direction = 'outgoing' AND status IN ('sent', 'delivered')
                """)
            // The search index only depends on the body, so status changes, receipts and edits of other columns
            // must not rewrite it (GRDB's own trigger fires on every UPDATE).
            try db.execute(sql: """
                DROP TRIGGER __message_ft_au;
                CREATE TRIGGER __message_ft_au AFTER UPDATE OF id, body ON message BEGIN
                    INSERT INTO message_ft(message_ft, rowid, body) VALUES('delete', old.id, old.body);
                    INSERT INTO message_ft(rowid, body) VALUES (new.id, new.body);
                END;
                """)
        }

        migrator.registerMigration("v16_link_preview") { db in
            // What was read from the pages linked in messages (title, description, a small picture), by address.
            try db.create(table: "link_preview") { t in
                t.primaryKey("url", .text)
                t.column("title", .text)
                t.column("summary", .text)
                t.column("siteName", .text)
                t.column("imageData", .blob)
                t.column("fetchedAt", .datetime).notNull()
                t.column("failed", .boolean).notNull().defaults(to: false)
            }
        }

        migrator.registerMigration("v17_room_kind") { db in
            try db.alter(table: "room") { t in
                t.add(column: "kind", .text)
            }
        }

        migrator.registerMigration("v18_attachment_freed") { db in
            try db.alter(table: "attachment") { t in
                t.add(column: "freedAt", .datetime)
            }
        }

        migrator.registerMigration("v19_message_occupant") { db in
            // The room's pseudonym of whoever wrote a room message (XEP-0421), to tell who may retract or correct it.
            try db.alter(table: "message") { t in
                t.add(column: "occupantId", .text)
            }
        }

        migrator.registerMigration("v20_notification_kinds") { db in
            // The kinds of alert chosen for one conversation (`NotificationKinds`); empty follows the ones in Settings.
            try db.alter(table: "conversation") { t in
                t.add(column: "notificationKinds", .integer)
            }
        }

        migrator.registerMigration("v21_media_library") { db in
            // Whether one conversation saves what it receives to the photo library (null follows Settings), and
            // when a file was saved, so that fetching it again does not save it twice.
            try db.alter(table: "conversation") { t in
                t.add(column: "savesMedia", .boolean)
            }
            try db.alter(table: "attachment") { t in
                t.add(column: "savedToLibraryAt", .datetime)
            }
        }

        migrator.registerMigration("v22_unseen_reactions") { db in
            // Reactions to messages of ours that were alerted and not seen yet: a reaction is no message, so the
            // icon badge has no other way to count it.
            try db.alter(table: "conversation") { t in
                t.add(column: "unseenReactions", .integer).notNull().defaults(to: 0)
            }
        }

        return migrator
    }
}
