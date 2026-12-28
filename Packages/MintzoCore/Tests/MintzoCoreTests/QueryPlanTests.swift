import Foundation
import GRDB
import XCTest
@testable import MintzoCore

/// Guards the hot queries against going back to reading a whole table: they run per message received or per
/// reconnect, so their cost must not grow with the size of the history.
final class QueryPlanTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let bob = "bob@example.org"

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    private final class Statements: @unchecked Sendable {
        private let lock = NSLock()
        private var sql: [String] = []
        func add(_ statement: String) { lock.lock(); sql.append(statement); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return sql }
        func clear() { lock.lock(); sql.removeAll(); lock.unlock() }
    }

    private func record(_ statements: Statements) async throws {
        try await store.database.writer.write { db in
            db.trace(options: .statement) { event in
                if case .statement(let info) = event { statements.add(info.sql) }
            }
        }
    }

    /// The plan, one line per step, of a statement that was run earlier.
    private func plan(of sql: String) async throws -> [String] {
        let placeholders = sql.filter { $0 == "?" }.count
        return try await store.database.writer.read { db in
            let unbound = [(any DatabaseValueConvertible)?](repeating: nil, count: placeholders)
            return try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: StatementArguments(unbound))
                .map { $0["detail"] as String }
        }
    }

    private func assertNoFullScan(of tables: [String], in statements: [String], file: StaticString = #filePath, line: UInt = #line) async throws {
        for sql in statements where sql.hasPrefix("SELECT") || sql.hasPrefix("UPDATE") {
            for step in try await plan(of: sql) {
                for table in tables where step.hasPrefix("SCAN \(table)") && !step.contains("USING") {
                    XCTFail("full scan of \(table) in: \(sql)\n\(step)", file: file, line: line)
                }
            }
        }
    }

    func testDuplicateChecksDoNotScanTheMessages() async throws {
        let incoming = IncomingMessage(
            accountId: account.id!, conversationJid: bob, kind: .chat, stanzaId: "m1", serverId: "S1",
            senderJid: bob, direction: .incoming, body: "hi", sentAt: t0)
        _ = try await store.ingest(incoming)

        let statements = Statements()
        try await record(statements)
        XCTAssertTrue(store.hasMessage(accountId: account.id!, serverId: "S1", stanzaId: "m1", senderJid: bob))
        statements.clear()
        // Neither id is known, so every lookup runs.
        XCTAssertFalse(store.hasMessage(accountId: account.id!, serverId: "S9", stanzaId: "m9", senderJid: bob))

        let lookups = statements.all.filter { $0.contains("EXISTS") }
        XCTAssertEqual(lookups.count, 4)
        try await assertNoFullScan(of: ["message", "message_correction"], in: lookups)
    }

    func testOutboxAndReadMarkersOnlyVisitTheRowsTheyNeed() async throws {
        let message = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: bob, kind: .chat, myJid: "me@example.org",
            stanzaId: "o1", body: "mine", now: t0)
        try await store.updateStatus(conversationId: message.conversationId, stanzaId: "o1", to: .sent)

        let statements = Statements()
        try await record(statements)
        _ = try await store.pendingOutgoing(accountId: account.id!)
        _ = try await store.pendingOutgoingItems(accountId: account.id!)
        _ = try await store.applyDeliveryStatus(
            accountId: account.id!, conversationJid: bob, stanzaId: "o1", status: .displayed)

        let outbox = statements.all.filter { $0.contains("'pending'") }
        XCTAssertEqual(outbox.count, 2)
        for sql in outbox {
            let steps = try await plan(of: sql)
            XCTAssertTrue(steps.contains { $0.contains("message_pending") }, "outbox without its index: \(steps)")
        }
        let marker = statements.all.filter { $0.hasPrefix("UPDATE message SET status = 'displayed'") }
        XCTAssertEqual(marker.count, 1)
        for sql in marker {
            let steps = try await plan(of: sql)
            XCTAssertTrue(steps.contains { $0.contains("message_awaiting_marker") }, "marker without its index: \(steps)")
        }
    }

    func testSearchFollowsTheBodyButNotOtherColumns() async throws {
        let message = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: bob, kind: .chat, myJid: "me@example.org",
            stanzaId: "o1", body: "meet at the harbour", now: t0)
        try await store.updateStatus(conversationId: message.conversationId, stanzaId: "o1", to: .sent)
        _ = try await store.applyDeliveryStatus(
            accountId: account.id!, conversationJid: bob, stanzaId: "o1", status: .delivered)
        var hits = try await store.search(accountId: account.id!, text: "harbour")
        XCTAssertEqual(hits.map(\.stanzaId), ["o1"])

        try await store.editOutgoing(messageId: message.id!, body: "meet at the station", now: t0 + 5)
        hits = try await store.search(accountId: account.id!, text: "harbour")
        XCTAssertTrue(hits.isEmpty, "the old text must leave the index")
        hits = try await store.search(accountId: account.id!, text: "station")
        XCTAssertEqual(hits.map(\.stanzaId), ["o1"])

        // The index is external content: a stale entry would make an integrity check fail.
        try await store.database.writer.write { db in
            try db.execute(sql: "INSERT INTO message_ft(message_ft, rank) VALUES('integrity-check', 1)")
        }
    }

    func testAnOnDiskDatabaseOpensAgainWithItsData() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mintzo.sqlite")

        let first = ChatStore(database: try MintzoDatabase.open(at: url))
        let account = try await first.upsertAccount(jid: "me@example.org")
        _ = try await first.ingest(IncomingMessage(
            accountId: account.id!, conversationJid: bob, kind: .chat, stanzaId: "m1", senderJid: bob,
            direction: .incoming, body: "kept", sentAt: t0))

        let second = ChatStore(database: try MintzoDatabase.open(at: url))
        XCTAssertTrue(second.hasMessage(accountId: account.id!, serverId: nil, stanzaId: "m1", senderJid: bob))
    }

    func testReplyContextsAreFoundByEitherId() async throws {
        let target = IncomingMessage(
            accountId: account.id!, conversationJid: bob, kind: .chat, stanzaId: "t1", serverId: "TS1",
            senderJid: bob, direction: .incoming, body: "question", sentAt: t0)
        let stored = try await store.ingest(target).message
        for (stanza, replyTo, offset) in [("r1", "t1", 5.0), ("r2", "TS1", 6.0)] {
            _ = try await store.ingest(IncomingMessage(
                accountId: account.id!, conversationJid: bob, kind: .chat, stanzaId: stanza,
                senderJid: bob, direction: .incoming, body: "answer", sentAt: t0 + offset,
                replyToStanzaId: replyTo))
        }
        let rows = try await store.messageRows(conversationId: stored.conversationId, myKey: "me@example.org")
        XCTAssertEqual(rows.compactMap { $0.replyTo?.targetMessageId }, [stored.id, stored.id])
    }

    func testTheGalleryReadsOnlyTheChatsOwnMessages() async throws {
        let stored = try await store.ingest(IncomingMessage(
            accountId: account.id!, conversationJid: bob, kind: .chat, stanzaId: "g1", senderJid: bob,
            direction: .incoming, body: "", sentAt: t0,
            attachments: [AttachmentDraft(url: "https://up.example.org/g", mimeType: "image/jpeg")]))
        let statements = Statements()
        try await record(statements)
        let items = try await store.galleryItems(conversationId: stored.message.conversationId)
        XCTAssertEqual(items.count, 1)

        let lookups = statements.all.filter { $0.contains("gallerySentAt") }
        XCTAssertEqual(lookups.count, 1)
        try await assertNoFullScan(of: ["message", "attachment"], in: lookups)
    }
}
