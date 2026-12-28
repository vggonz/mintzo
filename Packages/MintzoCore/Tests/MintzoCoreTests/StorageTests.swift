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

    // MARK: Gallery

    private func conversationId(_ jid: String) async throws -> Int64 {
        try await store.conversation(accountId: account.id!, jid: jid, kind: .chat).id!
    }

    func testTheGalleryListsOneChatNewestFirstAndKeepsWhatWasFreed() async throws {
        let photo = try await receive("p", name: "p.jpg", at: 0)
        let document = try await receive("d", name: "d.pdf", mime: "application/pdf", at: 10, direction: .outgoing)
        let clip = try await receive("v", name: "v.mp4", mime: "video/mp4", at: 20)
        try await receive("c", name: "c.jpg", conversation: "carol@example.org", at: 30)
        _ = try await store.freeLocalFiles(attachmentIds: [photo.id!], now: t0 + 100)

        let items = try await store.galleryItems(conversationId: try await conversationId("bob@example.org"))
        XCTAssertEqual(items.map(\.id), [clip.id, document.id, photo.id])
        XCTAssertEqual(items.map(\.sentAt), [t0 + 20, t0 + 10, t0])
        XCTAssertEqual(items.map(\.isOutgoing), [false, true, false])
        XCTAssertNil(items[2].attachment.localPath)
        XCTAssertEqual(items[2].attachment.freedAt, t0 + 100, "a freed file is still listed, to be fetched again")
    }

    func testAMessageTakenBackLeavesNothingInTheGallery() async throws {
        let sent = try await receive("s", name: "s.jpg", direction: .outgoing)
        try await receive("k", name: "k.jpg", at: 5)
        let id = try await conversationId("bob@example.org")
        var items = try await store.galleryItems(conversationId: id)
        XCTAssertEqual(items.count, 2)

        try await store.retractOutgoing(messageId: sent.messageId)
        items = try await store.galleryItems(conversationId: id)
        XCTAssertEqual(items.map(\.attachment.fileName), ["x"])
        XCTAssertEqual(items.map(\.sentAt), [t0 + 5])
    }

    func testTheGalleryStreamFollowsAFileComingToTheDevice() async throws {
        let remote = try await receive("r", name: nil)
        let id = try await conversationId("bob@example.org")
        var seen: [[String?]] = []
        for try await items in store.galleryStream(conversationId: id) {
            seen.append(items.map(\.attachment.localPath))
            if seen.count == 1 {
                try await store.setAttachmentLocalPath(id: remote.id!, localPath: "r.jpg")
            } else {
                break
            }
        }
        XCTAssertEqual(seen, [[nil], ["r.jpg"]])
    }

    func testTheGalleryGroupsByMonthAndSplitsMediaFromFiles() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func item(_ id: Int64, _ mime: String, _ sentAt: Date) -> GalleryItem {
            GalleryItem(
                attachment: Attachment(id: id, messageId: id, url: "u", mimeType: mime), sentAt: sentAt, isOutgoing: false)
        }
        func date(_ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
        }
        let items = [
            item(1, "image/png", date(12, 20)), item(2, "audio/mp4", date(12, 10)), item(3, "video/mp4", date(12, 1)),
            item(4, "application/pdf", date(11, 30)), item(5, "image/gif", date(11, 2)),
        ]
        let media = MediaGallery.months(of: items, in: .media, calendar: calendar)
        XCTAssertEqual(media.map { $0.items.map(\.id) }, [[1, 3], [5]])
        let firstOfDecember = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let firstOfNovember = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        XCTAssertEqual(media.map(\.start), [firstOfDecember, firstOfNovember])
        let files = MediaGallery.months(of: items, in: .files, calendar: calendar)
        XCTAssertEqual(files.map { $0.items.map(\.id) }, [[2], [4]])
        XCTAssertTrue(MediaGallery.months(of: [], in: .media, calendar: calendar).isEmpty)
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
