import GRDB
import XCTest

@testable import MintzoCore

final class StorageTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!
    private var files: AttachmentFiles!
    private var directory: URL!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let day: TimeInterval = 86_400

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
        directory = FileManager.default.temporaryDirectory.appending(path: "storage-\(UUID().uuidString)")
        files = AttachmentFiles(directory: directory)
        try files.prepare()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Planner

    private func file(
        _ id: Int64, kind: AttachmentKind = .image, bytes: Int64 = 100, conversation: Int64 = 1, age: TimeInterval = 0,
        outgoing: Bool = false, isProtected: Bool = false
    ) -> StoredFile {
        StoredFile(
            id: id, messageId: id, conversationId: conversation, localPath: "f\(id)", kind: kind, bytes: bytes,
            sentAt: t0 - age, isOutgoing: outgoing, isProtected: isProtected)
    }

    private func ids(_ files: [StoredFile]) -> [Int64] { files.map(\.id).sorted() }

    func testNothingIsFreedThatTheUserSentUnlessAsked() {
        let all = [file(1), file(2, outgoing: true)]
        XCTAssertEqual(ids(StoragePlanner.candidates(in: all, matching: FreeUpCriteria())), [1])
        XCTAssertEqual(ids(StoragePlanner.candidates(in: all, matching: FreeUpCriteria(includeOwn: true))), [1, 2])
    }

    func testAProtectedFileIsNeverACandidate() {
        let all = [file(1, isProtected: true), file(2, outgoing: true, isProtected: true), file(3)]
        XCTAssertEqual(ids(StoragePlanner.candidates(in: all, matching: FreeUpCriteria(includeOwn: true))), [3])
    }

    func testKindsAgeAndConversationNarrowTheSelection() {
        let all = [
            file(1, kind: .image, age: 40 * day), file(2, kind: .video, age: 40 * day),
            file(3, kind: .image, age: 5 * day), file(4, kind: .image, conversation: 2, age: 40 * day),
        ]
        let cutoff = t0 - 30 * day
        XCTAssertEqual(
            ids(StoragePlanner.candidates(in: all, matching: FreeUpCriteria(kinds: [.image], olderThan: cutoff))), [1, 4])
        XCTAssertEqual(
            ids(StoragePlanner.candidates(
                in: all, matching: FreeUpCriteria(kinds: [.image], olderThan: cutoff, conversationId: 2))), [4])
        XCTAssertEqual(ids(StoragePlanner.candidates(in: all, matching: FreeUpCriteria(kinds: []))), [])
    }

    func testAFileAsOldAsTheCutoffIsKept() {
        let exactly = file(1, age: 30 * day)
        XCTAssertTrue(StoragePlanner.candidates(in: [exactly], matching: FreeUpCriteria(olderThan: t0 - 30 * day)).isEmpty)
    }

    func testAgeOptionsCountBackInMonths() {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertNil(FreeUpAge.anyAge.cutoff(now: now))
        XCTAssertEqual(
            FreeUpAge.threeMonths.cutoff(now: now), calendar.date(byAdding: .month, value: -3, to: now))
        XCTAssertEqual(FreeUpAge.oneYear.cutoff(now: now), calendar.date(byAdding: .year, value: -1, to: now))
    }

    func testTotalsAddUpByKindAndConversationWithTheBiggestFirst() {
        let all = [
            file(1, kind: .image, bytes: 10), file(2, kind: .image, bytes: 20), file(3, kind: .video, bytes: 500, conversation: 2),
            file(4, kind: .file, bytes: 5, conversation: 3),
        ]
        XCTAssertEqual(StoragePlanner.totals(of: all), StorageTotals(count: 4, bytes: 535))
        let byKind = StoragePlanner.totalsByKind(of: all)
        XCTAssertEqual(byKind[.image], StorageTotals(count: 2, bytes: 30))
        XCTAssertEqual(byKind[.video], StorageTotals(count: 1, bytes: 500))
        XCTAssertNil(byKind[.audio])
        XCTAssertEqual(StoragePlanner.totalsByConversation(of: all).map(\.conversationId), [2, 1, 3])
        XCTAssertEqual(StoragePlanner.totals(of: []), .zero)
    }

    // MARK: Store

    /// Stores a message with one attachment, writing its file when `data` is given.
    @discardableResult
    private func receive(
        _ stanzaId: String, name: String?, data: Int = 10, url: String = "https://up.example.org/f", mime: String = "image/jpeg",
        conversation: String = "bob@example.org", at offset: TimeInterval = 0, direction: MessageDirection = .incoming,
        writeFile: Bool = true
    ) async throws -> Attachment {
        if let name, writeFile { try Data(count: data).write(to: files.url(for: name)) }
        let message = IncomingMessage(
            accountId: account.id!, conversationJid: conversation, kind: .chat, stanzaId: stanzaId,
            senderJid: direction == .incoming ? conversation : "me@example.org", direction: direction,
            body: "", sentAt: t0 + offset, countsAsUnread: false,
            attachments: [AttachmentDraft(url: url, localPath: name, mimeType: mime, fileName: "x", byteSize: Int64(data))])
        let result = try await store.ingest(message)
        let rows = try await store.messageRows(conversationId: result.message.conversationId, myKey: "me")
        return try XCTUnwrap(rows.first { $0.message.stanzaId == stanzaId }?.attachments.first)
    }

    func testStoredFilesCarryTheirMessageAndTheSizeOnDisk() async throws {
        let image = try await receive("a", name: "a.jpg", data: 30)
        _ = try await receive("b", name: "b.mp4", data: 70, mime: "video/mp4", at: 10)
        _ = try await receive("c", name: "c.jpg", conversation: "carol@example.org", direction: .outgoing)

        let stored = try await store.storedFiles(in: files)
        XCTAssertEqual(stored.count, 3)
        let first = try XCTUnwrap(stored.first { $0.id == image.id })
        XCTAssertEqual(first.bytes, 30)
        XCTAssertEqual(first.kind, .image)
        XCTAssertEqual(first.localPath, "a.jpg")
        XCTAssertEqual(first.sentAt, t0)
        XCTAssertFalse(first.isOutgoing)
        XCTAssertFalse(first.isProtected)
        XCTAssertEqual(Set(stored.map(\.kind)), [.image, .video])
        XCTAssertEqual(stored.filter(\.isOutgoing).count, 1)
        XCTAssertEqual(Set(stored.map(\.conversationId)).count, 2)
    }

    func testFilesMissingFromDiskAndRowsWithoutOneAreLeftOut() async throws {
        try await receive("gone", name: "gone.jpg", writeFile: false)
        try await receive("remote", name: nil)
        try await receive("here", name: "here.jpg")
        let stored = try await store.storedFiles(in: files)
        XCTAssertEqual(stored.map(\.localPath), ["here.jpg"])
    }

    func testAFileStillToBeSentOrNotSentIsProtected() async throws {
        let queued = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, myJid: "me@example.org",
            stanzaId: "q", body: "", attachments: [AttachmentDraft(url: "", localPath: "q.jpg", mimeType: "image/jpeg")],
            now: t0)
        try Data(count: 5).write(to: files.url(for: "q.jpg"))
        let uploaded = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, myJid: "me@example.org",
            stanzaId: "u", body: "", attachments: [AttachmentDraft(url: "https://up.example.org/u", localPath: "u.jpg", mimeType: "image/jpeg")],
            now: t0 + 1)
        try Data(count: 5).write(to: files.url(for: "u.jpg"))
        XCTAssertNotNil(queued.id)
        XCTAssertNotNil(uploaded.id)

        let stored = try await store.storedFiles(in: files)
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(stored.allSatisfy(\.isProtected), "both messages are still pending")

        try await store.updateStatus(conversationId: uploaded.conversationId, stanzaId: "u", to: .sent)
        let afterSend = try await store.storedFiles(in: files)
        XCTAssertEqual(afterSend.first { $0.localPath == "u.jpg" }?.isProtected, false)
        XCTAssertEqual(afterSend.first { $0.localPath == "q.jpg" }?.isProtected, true)
    }

    func testFreeingEmptiesThePathAndMarksTheAttachment() async throws {
        let attachment = try await receive("a", name: "a.jpg")
        let now = t0 + 100
        let names = try await store.freeLocalFiles(attachmentIds: [attachment.id!], now: now)
        XCTAssertEqual(names, ["a.jpg"])

        let conversationId = try await store.conversation(accountId: account.id!, jid: "bob@example.org", kind: .chat).id!
        let rows = try await store.messageRows(conversationId: conversationId, myKey: "me")
        let freed = try XCTUnwrap(rows.first?.attachments.first)
        XCTAssertNil(freed.localPath)
        XCTAssertEqual(freed.freedAt, now)
        XCTAssertEqual(freed.url, "https://up.example.org/f", "the address stays, so a tap can fetch it again")
        let stored = try await store.storedFiles(in: files)
        XCTAssertTrue(stored.isEmpty)
        let referenced = try await store.referencedFileNames()
        XCTAssertTrue(referenced.isEmpty)
    }

    func testFreeingSkipsWhatIsProtectedEvenWhenAskedFor() async throws {
        let queued = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, myJid: "me@example.org",
            stanzaId: "q", body: "", attachments: [AttachmentDraft(url: "https://up.example.org/q", localPath: "q.jpg")],
            now: t0)
        let pending = try await store.pendingOutgoingItems(accountId: account.id!)
        let id = try XCTUnwrap(pending.first?.attachments.first?.id)
        XCTAssertNotNil(queued.id)
        let noUrl = try await receive("n", name: "n.jpg", url: "")
        let names = try await store.freeLocalFiles(attachmentIds: [id, noUrl.id!])
        XCTAssertTrue(names.isEmpty)
        let referenced = try await store.referencedFileNames()
        XCTAssertEqual(referenced, ["q.jpg", "n.jpg"])
    }

    func testAFileAnotherAttachmentStillUsesIsNotReportedForDeletion() async throws {
        let first = try await receive("a", name: "shared.jpg")
        try await receive("b", name: "shared.jpg", writeFile: false)
        let names = try await store.freeLocalFiles(attachmentIds: [first.id!])
        XCTAssertTrue(names.isEmpty)
    }

    func testFreeingManyAttachmentsAtOnce() async throws {
        var ids: [Int64] = []
        for index in 0..<450 {
            let attachment = try await receive("m\(index)", name: nil, at: Double(index))
            ids.append(attachment.id!)
        }
        for id in ids { try await store.setAttachmentLocalPath(id: id, localPath: "p\(id).jpg") }
        let names = try await store.freeLocalFiles(attachmentIds: ids)
        XCTAssertEqual(names.count, 450)
        let referenced = try await store.referencedFileNames()
        XCTAssertTrue(referenced.isEmpty)
    }

    func testFetchingAFreedFileAgainClearsTheMark() async throws {
        let attachment = try await receive("a", name: "a.jpg")
        _ = try await store.freeLocalFiles(attachmentIds: [attachment.id!], now: t0)

        try await store.setAttachmentLocalPath(id: attachment.id!, localPath: nil)
        var current = try await attachmentRow(attachment.id!)
        XCTAssertNotNil(current.freedAt, "removing a path says nothing about having it back")

        try await store.setAttachmentLocalPath(id: attachment.id!, localPath: "again.jpg")
        current = try await attachmentRow(attachment.id!)
        XCTAssertEqual(current.localPath, "again.jpg")
        XCTAssertNil(current.freedAt)
    }

    func testLinkPreviewTotalsCountWhatIsStored() async throws {
        var totals = try await store.linkPreviewTotals()
        XCTAssertEqual(totals, .zero)
        try await store.saveLinkPreview(
            LinkPreviewRecord(url: "https://a.example/", title: "T", imageData: Data(count: 100), fetchedAt: t0))
        try await store.saveLinkPreview(LinkPreviewRecord(url: "https://b.example/", fetchedAt: t0, failed: true))
        totals = try await store.linkPreviewTotals()
        XCTAssertEqual(totals.count, 2)
        XCTAssertGreaterThan(totals.bytes, 100)
    }

    func testTheDatabaseUpgradesFromBeforeFilesCouldBeFreed() throws {
        let queue = try DatabaseQueue()
        try MintzoDatabase.migrator.migrate(queue, upTo: "v17_room_kind")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO account (jid, createdAt) VALUES ('me@example.org', ?)", arguments: [t0])
            try db.execute(
                sql: """
                    INSERT INTO conversation (accountId, jid, kind, isPinned, unreadCount, lastActivityAt, omemoEnabled, createdAt)
                    VALUES (1, 'bob@example.org', 'chat', 0, 0, ?, 0, ?)
                    """, arguments: [t0, t0])
            try db.execute(
                sql: """
                    INSERT INTO message (conversationId, stanzaId, senderJid, direction, body, sentAt, status)
                    VALUES (1, 'm', 'bob@example.org', 'incoming', '', ?, 'delivered')
                    """, arguments: [t0])
            try db.execute(sql: "INSERT INTO attachment (messageId, url, localPath) VALUES (1, 'https://x/y', 'y.jpg')")
        }
        try MintzoDatabase.migrator.migrate(queue)
        let attachment = try queue.read { db in try Attachment.fetchOne(db) }
        XCTAssertEqual(attachment?.localPath, "y.jpg")
        XCTAssertNil(attachment?.freedAt)
    }

    // MARK: Sizes

    func testSizesCountFilesAndWholeDirectoriesAndIgnoreWhatIsMissing() throws {
        let nested = directory.appending(path: "nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(count: 10).write(to: nested.appending(path: "a"))
        try Data(count: 5).write(to: directory.appending(path: "b"))
        XCTAssertEqual(StorageSizes.bytes(at: [directory]), 15)
        XCTAssertEqual(StorageSizes.bytes(at: [directory.appending(path: "b"), directory.appending(path: "missing")]), 5)
        XCTAssertEqual(StorageSizes.bytes(at: []), 0)
        let database = URL(fileURLWithPath: "/data/mintzo.sqlite")
        XCTAssertEqual(
            StorageSizes.databaseFiles(at: database).map(\.path),
            ["/data/mintzo.sqlite", "/data/mintzo.sqlite-wal", "/data/mintzo.sqlite-shm"])
    }

    private func attachmentRow(_ id: Int64) async throws -> Attachment {
        try await store.database.writer.read { db in try XCTUnwrap(Attachment.fetchOne(db, key: id)) }
    }
}
