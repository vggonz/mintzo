import GRDB
import XCTest

@testable import MintzoCore

/// A database written by an older build is opened by the current one: the data it holds has to come through every
/// later migration, because the migrations are all there is between a user's history and a newer app.
final class SchemaUpgradeTests: XCTestCase {
    private var directory: URL!
    private var url: URL { directory.appending(path: "mintzo.sqlite") }
    private let stamp = "2023-11-14 22:13:20.000"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "upgrade-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Builds the schema as it was after `migration` and fills it, the way that build did, then lets go of the file.
    private func writeOldDatabase(upTo migration: String, _ fill: (Database) throws -> Void) throws {
        let pool = try DatabasePool(path: url.path)
        try MintzoDatabase.migrator.migrate(pool, upTo: migration)
        try pool.write(fill)
        try pool.close()
    }

    func testEveryMigrationIsRegisteredOnceAndInOrder() {
        let names = MintzoDatabase.migrator.migrations
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertEqual(names.first, "v1_initial")
        let numbers = names.compactMap { Int($0.dropFirst().prefix { $0.isNumber }) }
        XCTAssertEqual(numbers, Array(1...names.count))
    }

    func testAFirstVersionDatabaseKeepsItsHistoryThroughEveryLaterMigration() async throws {
        try writeOldDatabase(upTo: "v1_initial") { db in
            try db.execute(sql: "INSERT INTO account (id, jid, displayName, isEnabled, createdAt) VALUES (1, 'me@example.org', 'Me', 1, ?)", arguments: [stamp])
            try db.execute(sql: """
                INSERT INTO conversation (id, accountId, jid, kind, title, isPinned, unreadCount, lastMessageId, lastActivityAt, omemoEnabled, createdAt)
                VALUES (1, 1, 'bob@example.org', 'chat', 'Bob', 1, 2, 2, ?, 1, ?)
                """, arguments: [stamp, stamp])
            try db.execute(sql: """
                INSERT INTO message (id, conversationId, stanzaId, serverId, senderJid, direction, body, sentAt, status, isEncrypted, isRetracted)
                VALUES (1, 1, 'm1', 'S1', 'bob@example.org', 'incoming', 'Bring the umbrella', ?, 'delivered', 0, 0),
                       (2, 1, 'm2', NULL, 'me@example.org', 'outgoing', 'Why?', ?, 'sent', 1, 0)
                """, arguments: [stamp, stamp])
            try db.execute(sql: """
                INSERT INTO attachment (id, messageId, url, mimeType, fileName, byteSize)
                VALUES (1, 1, 'https://up.example.org/a.jpg', 'image/jpeg', 'a.jpg', 1234)
                """)
            try db.execute(sql: "INSERT INTO reaction (messageId, senderKey, emoji, reactedAt) VALUES (1, 'bob@example.org', '👍', ?)", arguments: [stamp])
        }

        let database = try MintzoDatabase.open(at: url)
        let store = ChatStore(database: database)

        let accounts = try await store.accounts()
        XCTAssertEqual(accounts.map(\.jid), ["me@example.org"])
        XCTAssertEqual(accounts.first?.displayName, "Me")

        let conversation = try await store.conversation(accountId: 1, jid: "bob@example.org", kind: .chat)
        XCTAssertEqual(conversation.id, 1)
        XCTAssertEqual(conversation.title, "Bob")
        XCTAssertTrue(conversation.isPinned)
        XCTAssertTrue(conversation.omemoEnabled)
        XCTAssertEqual(conversation.unreadCount, 2)
        XCTAssertEqual(conversation.lastMessageId, 2)
        XCTAssertFalse(conversation.omemoPinned)
        XCTAssertNil(conversation.draft)

        let rows = try await store.messageRows(conversationId: 1, myKey: "me@example.org")
        XCTAssertEqual(rows.map(\.message.stanzaId), ["m1", "m2"])
        XCTAssertEqual(rows.map(\.message.body), ["Bring the umbrella", "Why?"])
        XCTAssertEqual(rows.map(\.message.serverId), ["S1", nil])
        XCTAssertEqual(rows.map(\.message.status), [.delivered, .sent])
        XCTAssertEqual(rows.map(\.message.isEncrypted), [false, true])
        XCTAssertEqual(rows.map(\.message.isMarkable), [false, false])
        XCTAssertEqual(rows.map(\.message.occupantId), [nil, nil], "a message kept from before has no room id")
        XCTAssertEqual(rows.map(\.message.decryptionFailed), [false, false])
        XCTAssertEqual(rows.map(\.message.sendError), [nil, nil])
        XCTAssertEqual(rows.map(\.message.replyToJid), [nil, nil])
        XCTAssertEqual(rows[0].attachments.map(\.url), ["https://up.example.org/a.jpg"])
        XCTAssertEqual(rows[0].attachments.map(\.byteSize), [1234])
        XCTAssertEqual(rows[0].attachments.map(\.freedAt), [nil])
        XCTAssertEqual(rows[0].reactions.map(\.emoji), ["👍"])
        XCTAssertEqual(rows[0].message.sentAt.timeIntervalSince1970, 1_700_000_000, accuracy: 1)

        // The search index was filled by the first version's trigger and is kept up to date by the one that replaced it.
        var found = try await store.search(accountId: 1, text: "umbrella")
        XCTAssertEqual(found.map(\.stanzaId), ["m1"])
        try await database.writer.write { db in try db.execute(sql: "UPDATE message SET body = 'Bring the coat' WHERE id = 1") }
        found = try await store.search(accountId: 1, text: "umbrella")
        XCTAssertEqual(found, [])
        found = try await store.search(accountId: 1, text: "coat")
        XCTAssertEqual(found.map(\.stanzaId), ["m1"])
        try await database.writer.write { db in try db.execute(sql: "UPDATE message SET status = 'displayed' WHERE id = 1") }
        found = try await store.search(accountId: 1, text: "coat")
        XCTAssertEqual(found.map(\.stanzaId), ["m1"])
    }

    func testTheDeviceKeysOfAnOlderBuildStillWorkAfterTheActivityColumnsAreAdded() async throws {
        let session = Data([9, 8, 7])
        try writeOldDatabase(upTo: "v13_peer_name") { db in
            try db.execute(sql: "INSERT INTO account (id, jid, createdAt) VALUES (1, 'me@example.org', ?)", arguments: [stamp])
            try db.execute(sql: "INSERT INTO omemo_account (accountId, registrationId, identityKeyPair) VALUES (1, 4242, ?)", arguments: [Data([1, 2, 3])])
            try db.execute(sql: """
                INSERT INTO omemo_identity (accountId, name, deviceId, publicKey, status, isOwn, createdAt)
                VALUES (1, 'me@example.org', 7, ?, 0, 1, ?), (1, 'bob@example.org', 11, ?, 4, 0, ?), (1, 'bob@example.org', 12, ?, 3, 0, ?)
                """, arguments: [Data([5]), stamp, Data([6]), stamp, Data([7]), stamp])
            try db.execute(sql: "INSERT INTO omemo_session (accountId, name, deviceId, record) VALUES (1, 'bob@example.org', 11, ?)", arguments: [session])
            try db.execute(sql: "INSERT INTO omemo_prekey (accountId, id, record) VALUES (1, 3, ?)", arguments: [Data([4])])
            try db.execute(sql: "INSERT INTO omemo_signed_prekey (accountId, id, record) VALUES (1, 1, ?)", arguments: [Data([4, 4])])
            try db.execute(sql: """
                INSERT INTO room (accountId, jid, nickname, name, autojoin, isBookmarked, createdAt)
                VALUES (1, 'room@conference.example.org', 'me', 'The room', 1, 1, ?)
                """, arguments: [stamp])
        }

        let database = try MintzoDatabase.open(at: url)
        let store = OMEMOStore(database: database, accountId: 1, ownJid: "me@example.org")
        XCTAssertEqual(store.registrationId(), 4242)
        XCTAssertEqual(store.identityKeyPair(), Data([1, 2, 3]))
        XCTAssertEqual(try store.hasOwnIdentity(), true)

        let verified = try XCTUnwrap(store.identity(name: "bob@example.org", deviceId: 11))
        XCTAssertEqual(verified.status, OMEMOIdentityStatus(trust: .verified))
        XCTAssertNil(verified.lastSeenAt)
        XCTAssertNil(verified.lastResource)
        let inactive = try XCTUnwrap(store.identity(name: "bob@example.org", deviceId: 12))
        XCTAssertEqual(inactive.status, OMEMOIdentityStatus(trust: .trusted, isActive: false))
        XCTAssertTrue(try XCTUnwrap(store.identity(name: "me@example.org", deviceId: 7)).isOwn)

        XCTAssertEqual(store.sessionRecord(name: "bob@example.org", deviceId: 11), session)
        XCTAssertEqual(store.sessionDevices(name: "bob@example.org", activeAndTrusted: true), [11])
        XCTAssertEqual(store.preKey(id: 3), Data([4]))
        XCTAssertEqual(store.signedPreKey(id: 1), Data([4, 4]))
        XCTAssertTrue(store.isTrusted(name: "bob@example.org", deviceId: 11, publicKey: Data([6])))
        XCTAssertFalse(store.isTrusted(name: "bob@example.org", deviceId: 11, publicKey: Data([66])))

        store.recordActivity(name: "bob@example.org", deviceId: 11, resource: "Phone.x7Kq", at: Date(timeIntervalSince1970: 1_700_000_000))
        let active = try XCTUnwrap(store.identity(name: "bob@example.org", deviceId: 11))
        XCTAssertEqual(active.lastResource, "Phone.x7Kq")
        XCTAssertEqual(active.status, OMEMOIdentityStatus(trust: .verified))

        let rooms = try await ChatStore(database: database).rooms(accountId: 1)
        XCTAssertEqual(rooms.map(\.jid), ["room@conference.example.org"])
        XCTAssertEqual(rooms.map(\.name), ["The room"])
        XCTAssertEqual(rooms.map(\.kind), [nil])
    }

    func testTheCallsAvatarsAndNamesOfAnOlderBuildAreKept() async throws {
        try writeOldDatabase(upTo: "v12_draft") { db in
            try db.execute(sql: "INSERT INTO account (id, jid, createdAt) VALUES (1, 'me@example.org', ?)", arguments: [stamp])
            try db.execute(sql: """
                INSERT INTO conversation (id, accountId, jid, kind, lastActivityAt, createdAt, draft)
                VALUES (1, 1, 'bob@example.org', 'chat', ?, ?, 'half a thought')
                """, arguments: [stamp, stamp])
            try db.execute(sql: """
                INSERT INTO call_log (accountId, sid, peerJid, direction, media, outcome, startedAt, endedAt)
                VALUES (1, 'sid1', 'bob@example.org', 'incoming', 'audio', 'missed', ?, ?)
                """, arguments: [stamp, stamp])
            try db.execute(sql: "INSERT INTO avatar (accountId, jid, hash, updatedAt) VALUES (1, 'bob@example.org', 'abc123', ?)", arguments: [stamp])
        }

        let database = try MintzoDatabase.open(at: url)
        let store = ChatStore(database: database)
        let conversation = try await store.conversation(accountId: 1, jid: "bob@example.org", kind: .chat)
        XCTAssertEqual(conversation.draft, "half a thought")
        let counts = try await database.writer.read { db in
            (
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM call_log WHERE sid = 'sid1' AND outcome = 'missed'"),
                try String.fetchOne(db, sql: "SELECT hash FROM avatar WHERE jid = 'bob@example.org'"),
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM peer_name"),
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM link_preview")
            )
        }
        XCTAssertEqual(counts.0, 1)
        XCTAssertEqual(counts.1, "abc123")
        XCTAssertEqual(counts.2, 0)
        XCTAssertEqual(counts.3, 0)
    }

    func testOpeningAnUpToDateDatabaseAgainChangesNothing() async throws {
        let first = try MintzoDatabase.open(at: url)
        _ = try await ChatStore(database: first).upsertAccount(jid: "me@example.org")
        let second = try MintzoDatabase.open(at: url)
        let accounts = try await ChatStore(database: second).accounts()
        XCTAssertEqual(accounts.map(\.jid), ["me@example.org"])
        let applied = try await second.writer.read { db in try MintzoDatabase.migrator.appliedIdentifiers(db) }
        XCTAssertEqual(applied, Set(MintzoDatabase.migrator.migrations))
    }
}
