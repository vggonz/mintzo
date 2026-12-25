import XCTest
@testable import MintzoCore

final class ChatStoreTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    private func incoming(
        _ stanzaId: String, serverId: String? = nil, body: String = "hello", at offset: TimeInterval = 0,
        direction: MessageDirection = .incoming, conversation: String = "bob@example.org",
        kind: ConversationKind = .chat, sender: String = "bob@example.org", unread: Bool = true
    ) -> IncomingMessage {
        IncomingMessage(
            accountId: account.id!, conversationJid: conversation, kind: kind, stanzaId: stanzaId,
            serverId: serverId, senderJid: sender, direction: direction, body: body,
            sentAt: t0 + offset, countsAsUnread: unread)
    }

    func testUpsertAccountIsIdempotent() async throws {
        let again = try await store.upsertAccount(jid: "me@example.org", displayName: "Me")
        XCTAssertEqual(again.id, account.id)
        XCTAssertEqual(again.displayName, "Me")
    }

    func testIngestInsertsAndTracksUnreadAndLastMessage() async throws {
        let first = try await store.ingest(incoming("m1", at: 0))
        let second = try await store.ingest(incoming("m2", body: "second", at: 10))
        guard case .inserted = first, case .inserted = second else { return XCTFail("expected inserted") }

        var items = try await firstValue(store.conversationListStream(accountId: account.id!))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].conversation.unreadCount, 2)
        XCTAssertEqual(items[0].lastBody, "second")

        try await store.markRead(conversationId: items[0].conversation.id!)
        items = try await firstValue(store.conversationListStream(accountId: account.id!))
        XCTAssertEqual(items[0].conversation.unreadCount, 0)
    }

    func testOldHistoryDoesNotReplaceLastMessageNorCountUnread() async throws {
        _ = try await store.ingest(incoming("new", body: "newer", at: 100))
        _ = try await store.ingest(incoming("old", serverId: "arch-1", body: "older", at: 1, unread: false))
        let items = try await firstValue(store.conversationListStream(accountId: account.id!))
        XCTAssertEqual(items[0].lastBody, "newer")
        XCTAssertEqual(items[0].conversation.unreadCount, 1)
    }

    func testDuplicateByServerId() async throws {
        _ = try await store.ingest(incoming("a", serverId: "S1"))
        let again = try await store.ingest(incoming("a2", serverId: "S1"))
        guard case .duplicate = again else { return XCTFail("expected duplicate: \(again)") }
        let rows = try await store.messageRows(conversationId: again.message.conversationId, myKey: "me@example.org")
        XCTAssertEqual(rows.count, 1)
    }

    func testOutgoingEchoMergesAndCompletesServerId() async throws {
        let queued = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "room@muc.example.org", kind: .groupchat,
            myJid: "me@example.org", stanzaId: "out-1", body: "hello room", now: t0)
        XCTAssertEqual(queued.status, .pending)

        let echo = try await store.ingest(incoming(
            "out-1", serverId: "muc-9", body: "hello room", direction: .outgoing,
            conversation: "room@muc.example.org", kind: .groupchat, sender: "me@example.org"))
        guard case .merged(let merged) = echo else { return XCTFail("expected merged: \(echo)") }
        XCTAssertEqual(merged.serverId, "muc-9")
        XCTAssertEqual(merged.status, .sent)
        let rows = try await store.messageRows(conversationId: merged.conversationId, myKey: "me@example.org")
        XCTAssertEqual(rows.count, 1)
    }

    func testStatusOnlyMovesForward() async throws {
        let queued = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat,
            myJid: "me@example.org", stanzaId: "o1", body: "x", now: t0)
        let cid = queued.conversationId
        var moved = try await store.updateStatus(conversationId: cid, stanzaId: "o1", to: .delivered)
        XCTAssertTrue(moved)
        moved = try await store.updateStatus(conversationId: cid, stanzaId: "o1", to: .sent)
        XCTAssertFalse(moved)
        moved = try await store.updateStatus(conversationId: cid, stanzaId: "o1", to: .failed)
        XCTAssertFalse(moved)
        moved = try await store.updateStatus(conversationId: cid, stanzaId: "o1", to: .displayed)
        XCTAssertTrue(moved)
    }

    func testPendingOutgoingReturnsOnlyPendingInOrder() async throws {
        for (id, offset) in [("p2", 20.0), ("p1", 10.0), ("p3", 30.0)] {
            _ = try await store.queueOutgoing(
                accountId: account.id!, conversationJid: "bob@example.org", kind: .chat,
                myJid: "me@example.org", stanzaId: id, body: id, now: t0 + offset)
        }
        let cid = try await store.conversation(accountId: account.id!, jid: "bob@example.org", kind: .chat).id!
        try await store.updateStatus(conversationId: cid, stanzaId: "p3", to: .sent)
        let pending = try await store.pendingOutgoing(accountId: account.id!)
        XCTAssertEqual(pending.map(\.stanzaId), ["p1", "p2"])
    }

    func testUnconfirmedMessagesAreQueuedAgainButNotThoseTheServerHas() async throws {
        let me = "me@example.org"
        for id in ["n1", "n2", "n3", "n4"] {
            _ = try await store.queueOutgoing(
                accountId: account.id!, conversationJid: me, kind: .chat, myJid: me, stanzaId: id, body: id, now: t0)
        }
        let cid = try await store.conversation(accountId: account.id!, jid: me, kind: .chat).id!
        for id in ["n1", "n2", "n3"] { try await store.updateStatus(conversationId: cid, stanzaId: id, to: .sent) }
        // n2 came back from the server with its archive id; n3 was not named.
        _ = try await store.ingest(incoming("n2", serverId: "S2", body: "n2", direction: .outgoing, conversation: me, sender: me))

        let queued = try await store.requeueUnconfirmed(accountId: account.id!, stanzaIds: ["n1", "n2", "n4", "unknown"])
        XCTAssertEqual(queued, 1, "only n1 was sent, unconfirmed and named; n4 was never sent")
        let pending = try await store.pendingOutgoing(accountId: account.id!)
        XCTAssertEqual(pending.map(\.stanzaId), ["n1", "n4"])
        let none = try await store.requeueUnconfirmed(accountId: account.id!, stanzaIds: [])
        XCTAssertEqual(none, 0)
    }

    func testMessagePagingIsChronological() async throws {
        for i in 0..<10 { _ = try await store.ingest(incoming("m\(i)", at: Double(i))) }
        let cid = try await store.conversation(accountId: account.id!, jid: "bob@example.org", kind: .chat).id!
        let page = try await store.messageRows(conversationId: cid, limit: 4, myKey: "me")
        XCTAssertEqual(page.map(\.message.stanzaId), ["m6", "m7", "m8", "m9"])
    }

    func testAttachmentsAreStoredWithMessage() async throws {
        var message = incoming("f1", body: "https://up.example.org/a.jpg")
        message.attachments = [AttachmentDraft(url: "https://up.example.org/a.jpg", mimeType: "image/jpeg", byteSize: 1234, width: 640, height: 480)]
        let result = try await store.ingest(message)
        let rows = try await store.messageRows(conversationId: result.message.conversationId, myKey: "me")
        XCTAssertEqual(rows[0].attachments.count, 1)
        XCTAssertEqual(rows[0].attachments[0].mimeType, "image/jpeg")
    }

    func testQueuedFileIsUploadedLaterAndShownInTheList() async throws {
        let draft = AttachmentDraft(url: "", localPath: "A1.jpg", mimeType: "image/jpeg", fileName: "A1.jpg", byteSize: 10)
        let message = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, myJid: "me@example.org",
            stanzaId: "up1", body: "", attachments: [draft], now: t0)
        var pending = try await store.pendingOutgoingItems(accountId: account.id!)
        XCTAssertEqual(pending.count, 1)
        let queued = try XCTUnwrap(pending[0].attachments.first)
        XCTAssertFalse(queued.isUploaded)
        XCTAssertEqual(queued.localPath, "A1.jpg")

        let secret = Data(repeating: 7, count: 44)
        try await store.setAttachmentUploaded(id: queued.id!, url: "https://up.example.org/x/A1.jpg", secret: secret)
        pending = try await store.pendingOutgoingItems(accountId: account.id!)
        let uploaded = try XCTUnwrap(pending[0].attachments.first)
        XCTAssertTrue(uploaded.isUploaded)
        XCTAssertEqual(uploaded.encryptionSecret, secret)
        XCTAssertTrue(uploaded.shareLink.hasPrefix("aesgcm://up.example.org/x/A1.jpg#"))

        try await store.setAttachmentLocalPath(id: queued.id!, localPath: nil)
        let rows = try await store.messageRows(conversationId: message.conversationId, myKey: "me")
        XCTAssertNil(rows[0].attachments[0].localPath)

        let list = try await firstValue(store.conversationListStream(accountId: account.id!))
        XCTAssertEqual(list.first?.lastAttachmentKind, .image)
    }

    func testReferencedFileNamesCoverEveryAttachmentWithAFile() async throws {
        let withFile = AttachmentDraft(url: "", localPath: "A1.jpg", mimeType: "image/jpeg")
        let remoteOnly = AttachmentDraft(url: "https://up.example.org/b.jpg", mimeType: "image/jpeg")
        _ = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, myJid: "me@example.org",
            stanzaId: "r1", body: "", attachments: [withFile, remoteOnly], now: t0)
        let names = try await store.referencedFileNames()
        XCTAssertEqual(names, ["A1.jpg"])
    }

    func testFullTextSearch() async throws {
        _ = try await store.ingest(incoming("s1", body: "Meet me at the café at ten"))
        _ = try await store.ingest(incoming("s2", body: "Buy bread"))
        let hits = try await store.search(accountId: account.id!, text: "cafe")
        XCTAssertEqual(hits.map(\.stanzaId), ["s1"])
        let none = try await store.search(accountId: account.id!, text: "   ")
        XCTAssertTrue(none.isEmpty)
    }

    func testMessageDepthCountsTheMessagesAsNewOrNewerInTheSameConversation() async throws {
        let oldest = try await store.ingest(incoming("d1", at: 0)).message
        _ = try await store.ingest(incoming("d2", at: 10))
        let newest = try await store.ingest(incoming("d3", at: 20)).message
        _ = try await store.ingest(incoming("other", at: 30, conversation: "carol@example.org", sender: "carol@example.org"))
        let depthOfOldest = try await store.messageDepth(messageId: oldest.id!)
        let depthOfNewest = try await store.messageDepth(messageId: newest.id!)
        let depthOfUnknown = try await store.messageDepth(messageId: 9_999)
        XCTAssertEqual(depthOfOldest, 3)
        XCTAssertEqual(depthOfNewest, 1)
        XCTAssertEqual(depthOfUnknown, 0)
    }

    func testLookUpQuoteLooksOnlyAtEarlierMessagesOfTheSameConversation() async throws {
        _ = try await store.ingest(incoming("q0", body: "Bring the umbrella", at: 0))
        let quoted = try await store.ingest(incoming("q1", body: "Bring the umbrella", at: 10)).message
        _ = try await store.ingest(incoming("q2", body: "Other topic", at: 20))
        let answer = try await store.ingest(incoming("q3", body: "> Bring the umbrella\nWhy?", at: 30, direction: .outgoing)).message
        let later = try await store.ingest(incoming("q4", body: "Bring the umbrella", at: 40)).message
        _ = try await store.ingest(incoming(
            "q5", body: "Bring the umbrella", at: 5, conversation: "carol@example.org", sender: "carol@example.org"))

        let found = try await store.lookUpQuote(messageId: answer.id!, quote: "Bring the umbrella").messageId
        XCTAssertEqual(found, quoted.id)
        let missing = try await store.lookUpQuote(messageId: answer.id!, quote: "Never said").messageId
        XCTAssertNil(missing)
        let nothingBefore = try await store.lookUpQuote(messageId: 1, quote: "Bring the umbrella").messageId
        XCTAssertNil(nothingBefore)
        XCTAssertNotEqual(found, later.id)
    }

    func testLookUpQuoteIgnoresTakenBackMessagesAndReachesBeyondTheLookback() async throws {
        let old = try await store.ingest(incoming("w0", body: "A very old remark", at: 0)).message
        _ = try await store.ingest(incoming("w1", body: "Taken back text", at: 5))
        _ = try await store.applyRetraction(
            accountId: account.id!, conversationJid: "bob@example.org", targetId: "w1", senderJid: "bob@example.org")
        for index in 0..<4 { _ = try await store.ingest(incoming("w\(index + 2)", body: "filler \(index)", at: 10 + Double(index))) }
        let answer = try await store.ingest(incoming("w9", body: "> A very old remark\nTrue", at: 60, direction: .outgoing)).message

        let wide = try await store.lookUpQuote(messageId: answer.id!, quote: "A very old remark").messageId
        XCTAssertEqual(wide, old.id)
        let narrow = try await store.lookUpQuote(messageId: answer.id!, quote: "A very old remark", lookback: 3)
        XCTAssertEqual(narrow.messageId, old.id)
        XCTAssertEqual(narrow.stage, .conversation)
        XCTAssertEqual(narrow.summary, "found by exact in conversation (recent=3 indexed=1)")
        let retracted = try await store.lookUpQuote(messageId: answer.id!, quote: "Taken back text", lookback: 3).messageId
        XCTAssertNil(retracted)
    }

    func testAPhraseFromTheMiddleOfAnOldMessageIsFoundBeyondTheRecentOnes() async throws {
        let old = try await store.ingest(incoming(
            "p0", body: "Details page works. Can we have that in the three dot menu too? Saves a tap.", at: 0,
            conversation: "room@conference.example.org", kind: .groupchat, sender: "room@conference.example.org/featherwatt")
        ).message
        for index in 1...6 {
            _ = try await store.ingest(incoming(
                "p\(index)", body: "chatter \(index)", at: Double(index), conversation: "room@conference.example.org",
                kind: .groupchat, sender: "room@conference.example.org/someone"))
        }
        let answer = try await store.ingest(incoming(
            "p9", body: "featherwatt: \n> Can we have that in the three dot menu too?\nIt has been there for years", at: 60,
            direction: .outgoing, conversation: "room@conference.example.org", kind: .groupchat)).message

        let lookup = try await store.lookUpQuote(
            messageId: answer.id!, quote: "… Can we have that in the three dot menu too?", lookback: 4)
        XCTAssertEqual(lookup.messageId, old.id)
        XCTAssertEqual(lookup.stage, .conversation)
        XCTAssertEqual(lookup.tier, .contained)
        let unknown = try await store.lookUpQuote(messageId: answer.id!, quote: "Something nobody wrote here", lookback: 4)
        XCTAssertNil(unknown.messageId)
        XCTAssertEqual(unknown.summary, "not found (recent=4 indexed=0)")
    }

    func testDraftsAreKeptPerConversationAndBlankTextClearsThem() async throws {
        let bob = try await store.ingest(incoming("dr1", at: 0)).message.conversationId
        let carol = try await store.ingest(incoming("dr2", at: 1, conversation: "carol@example.org", sender: "carol@example.org"))
            .message.conversationId

        try await store.setDraft(conversationId: bob, "half a thought")
        var items = try await firstValue(store.conversationListStream(accountId: account.id!))
        XCTAssertEqual(items.first { $0.conversation.id == bob }?.conversation.draft, "half a thought")
        XCTAssertNil(items.first { $0.conversation.id == carol }?.conversation.draft)

        try await store.setDraft(conversationId: bob, " \n ")
        items = try await firstValue(store.conversationListStream(accountId: account.id!))
        XCTAssertNil(items.first { $0.conversation.id == bob }?.conversation.draft)
    }

    func testMuteDurationsExpireOnTheirOwnAndForeverSurvivesTheDatabase() async throws {
        let bob = try await store.ingest(incoming("mu1", at: 0)).message.conversationId
        let now = Date()

        try await store.setMuted(conversationId: bob, until: MuteDuration.oneWeek.end(from: now))
        var items = try await firstValue(store.conversationListStream(accountId: account.id!))
        var conversation = try XCTUnwrap(items.first { $0.conversation.id == bob }?.conversation)
        XCTAssertTrue(conversation.isMuted(at: now))
        XCTAssertFalse(conversation.isMuted(at: now.addingTimeInterval(8 * 24 * 3600)))
        XCTAssertFalse(conversation.isMutedForever(at: now))

        try await store.setMuted(conversationId: bob, until: MuteDuration.forever.end(from: now))
        items = try await firstValue(store.conversationListStream(accountId: account.id!))
        conversation = try XCTUnwrap(items.first { $0.conversation.id == bob }?.conversation)
        XCTAssertTrue(conversation.isMuted(at: now.addingTimeInterval(20 * 365 * 24 * 3600)))
        XCTAssertTrue(conversation.isMutedForever(at: now))

        try await store.setMuted(conversationId: bob, until: nil)
        items = try await firstValue(store.conversationListStream(accountId: account.id!))
        conversation = try XCTUnwrap(items.first { $0.conversation.id == bob }?.conversation)
        XCTAssertFalse(conversation.isMuted(at: now))
    }

    // MARK: Reactions

    func testReactionsReplaceSenderSetAndAggregate() async throws {
        let m = try await store.ingest(incoming("r1", serverId: "S-r1")).message
        let cid = m.conversationId

        var result = try await store.applyReactions(
            conversationId: cid, target: .stanzaId("r1"), senderKey: "bob@example.org", emojis: ["👍", "❤️"], at: t0 + 1)
        XCTAssertEqual(result, .applied(messageId: m.id!))
        _ = try await store.applyReactions(
            conversationId: cid, target: .serverId("S-r1"), senderKey: "me@example.org", emojis: ["👍"], at: t0 + 2)

        var rows = try await store.messageRows(conversationId: cid, myKey: "me@example.org")
        XCTAssertEqual(rows[0].reactions.map(\.emoji), ["👍", "❤️"])
        XCTAssertEqual(rows[0].reactions.map(\.count), [2, 1])
        XCTAssertEqual(rows[0].reactions.map(\.reactedByMe), [true, false])

        // Bob changes: now only 😂 (the full set replaces the previous one).
        result = try await store.applyReactions(
            conversationId: cid, target: .stanzaId("r1"), senderKey: "bob@example.org", emojis: ["😂"], at: t0 + 3)
        XCTAssertEqual(result, .applied(messageId: m.id!))
        rows = try await store.messageRows(conversationId: cid, myKey: "me@example.org")
        XCTAssertEqual(Set(rows[0].reactions.map(\.emoji)), ["👍", "😂"])

        // Empty set = retract all.
        _ = try await store.applyReactions(
            conversationId: cid, target: .stanzaId("r1"), senderKey: "bob@example.org", emojis: [], at: t0 + 4)
        rows = try await store.messageRows(conversationId: cid, myKey: "me@example.org")
        XCTAssertEqual(rows[0].reactions.map(\.emoji), ["👍"])
    }

    func testStaleAndUnknownReactionTargets() async throws {
        let m = try await store.ingest(incoming("r2")).message
        let cid = m.conversationId
        _ = try await store.applyReactions(
            conversationId: cid, target: .stanzaId("r2"), senderKey: "bob@example.org", emojis: ["👍"], at: t0 + 10)
        let stale = try await store.applyReactions(
            conversationId: cid, target: .stanzaId("r2"), senderKey: "bob@example.org", emojis: ["😂"], at: t0 + 5)
        XCTAssertEqual(stale, .stale)
        let unknown = try await store.applyReactions(
            conversationId: cid, target: .stanzaId("nope"), senderKey: "bob@example.org", emojis: ["👍"], at: t0)
        XCTAssertEqual(unknown, .unknownTarget)
        let rows = try await store.messageRows(conversationId: cid, myKey: "me")
        XCTAssertEqual(rows[0].reactions.map(\.emoji), ["👍"])
    }

    func testReactionsFromTheNetworkNameTheConversationByAddress() async throws {
        let m = try await store.ingest(incoming("r3")).message
        let applied = try await store.applyReactions(
            accountId: account.id!, conversationJid: "bob@example.org", target: .stanzaId("r3"),
            senderKey: "bob@example.org", emojis: ["👍"], at: t0 + 1)
        XCTAssertEqual(applied, .applied(messageId: m.id!))
        // Another conversation cannot react to this message, even by knowing its id.
        let otherConversation = try await store.applyReactions(
            accountId: account.id!, conversationJid: "carol@example.org", target: .stanzaId("r3"),
            senderKey: "carol@example.org", emojis: ["👍"], at: t0 + 1)
        XCTAssertEqual(otherConversation, .unknownTarget)
    }

    func testDeletingConversationCascades() async throws {
        let m = try await store.ingest(incoming("c1")).message
        _ = try await store.applyReactions(
            conversationId: m.conversationId, target: .stanzaId("c1"), senderKey: "bob", emojis: ["👍"], at: t0)
        try await store.database.writer.write { db in
            try db.execute(sql: "DELETE FROM conversation")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM message"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM reaction"), 0)
        }
    }

    // MARK: Helpers

    private func firstValue<T: Sendable>(_ stream: AsyncThrowingStream<T, Error>) async throws -> T {
        for try await value in stream { return value }
        XCTFail("the stream ended without a value")
        throw CancellationError()
    }
}
