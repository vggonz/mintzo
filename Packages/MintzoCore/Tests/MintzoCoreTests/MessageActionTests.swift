import XCTest
@testable import MintzoCore

final class MessageActionTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let bob = "bob@example.org"

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    private func incoming(
        _ stanzaId: String, body: String = "hello", at offset: TimeInterval = 0, serverId: String? = nil,
        replaces: String? = nil, encrypted: Bool = false, retracted: Bool = false,
        conversation: String = "bob@example.org", kind: ConversationKind = .chat, sender: String = "bob@example.org",
        attachments: [AttachmentDraft] = [], occupantId: String? = nil
    ) -> IncomingMessage {
        IncomingMessage(
            accountId: account.id!, conversationJid: conversation, kind: kind, stanzaId: stanzaId, serverId: serverId,
            senderJid: sender, direction: .incoming, body: body, sentAt: t0 + offset, isEncrypted: encrypted,
            attachments: attachments, replaces: replaces, isRetracted: retracted, occupantId: occupantId)
    }

    private func sendAndConfirm(_ stanzaId: String, body: String = "mine", serverId: String? = nil) async throws -> Message {
        let message = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: bob, kind: .chat, myJid: "me@example.org",
            stanzaId: stanzaId, body: body, now: t0)
        let conversationId = message.conversationId
        try await store.updateStatus(conversationId: conversationId, stanzaId: stanzaId, to: .sent)
        return try await store.database.writer.read { try Message.fetchOne($0, key: message.id!)! }
    }

    private func fetch(_ id: Int64) async throws -> Message {
        try await store.database.writer.read { try Message.fetchOne($0, key: id)! }
    }

    // MARK: Corrections received

    func testACorrectionReplacesTheTextInPlace() async throws {
        let original = try await store.ingest(incoming("m1", body: "helo")).message
        let result = try await store.ingest(incoming("m2", body: "hello", at: 5, replaces: "m1"))
        guard case .corrected(let corrected) = result else { return XCTFail("expected corrected, got \(result)") }
        XCTAssertEqual(corrected.id, original.id)
        XCTAssertEqual(corrected.body, "hello")
        XCTAssertEqual(corrected.editedAt, t0 + 5)
        XCTAssertEqual(corrected.sentAt, t0, "the message keeps its place")
        let rows = try await store.messageRows(conversationId: original.conversationId, myKey: "me@example.org")
        XCTAssertEqual(rows.count, 1)
        await expect(try await store.search(accountId: account.id!, text: "hello").count, 1)
        await expect(try await store.search(accountId: account.id!, text: "helo").count, 0)
    }

    func testACorrectionDoesNotCountAsUnread() async throws {
        let original = try await store.ingest(incoming("m1")).message
        _ = try await store.ingest(incoming("m2", body: "fixed", at: 5, replaces: "m1"))
        let conversation = try await store.database.writer.read { try Conversation.fetchOne($0, key: original.conversationId)! }
        XCTAssertEqual(conversation.unreadCount, 1)
    }

    func testACorrectionOfAnUnknownMessageIsStoredAsOne() async throws {
        let result = try await store.ingest(incoming("m2", body: "fixed", replaces: "gone"))
        guard case .inserted(let message) = result else { return XCTFail("expected inserted") }
        XCTAssertEqual(message.body, "fixed")
        XCTAssertNil(message.editedAt)
    }

    func testOnlyTheAuthorCanCorrect() async throws {
        let original = try await store.ingest(incoming("m1", body: "mine")).message
        let result = try await store.ingest(incoming("m2", body: "forged", at: 5, replaces: "m1", sender: "mallory@example.org"))
        guard case .inserted = result else { return XCTFail("expected inserted") }
        await expect(try await fetch(original.id!).body, "mine")
    }

    func testATakenOverNicknameCannotCorrectWhatItsPreviousOwnerSaid() async throws {
        let room = "team@rooms.example.org"
        let alice = "\(room)/alice"
        let original = try await store.ingest(incoming(
            "a1", body: "mine", conversation: room, kind: .groupchat, sender: alice, occupantId: "occ-A")).message

        let forged = try await store.ingest(incoming(
            "a2", body: "forged", at: 5, replaces: "a1", conversation: room, kind: .groupchat, sender: alice,
            occupantId: "occ-M"))
        guard case .inserted = forged else { return XCTFail("expected inserted, got \(forged)") }
        let noId = try await store.ingest(incoming(
            "a3", body: "forged again", at: 6, replaces: "a1", conversation: room, kind: .groupchat, sender: alice))
        guard case .inserted = noId else { return XCTFail("expected inserted, got \(noId)") }
        await expect(try await fetch(original.id!).body, "mine")

        let genuine = try await store.ingest(incoming(
            "a4", body: "fixed", at: 7, replaces: "a1", conversation: room, kind: .groupchat, sender: alice,
            occupantId: "occ-A"))
        guard case .corrected = genuine else { return XCTFail("expected corrected, got \(genuine)") }
        await expect(try await fetch(original.id!).body, "fixed")
    }

    func testACorrectionStillWorksInARoomThatGivesNoOccupantIds() async throws {
        let room = "team@rooms.example.org"
        let alice = "\(room)/alice"
        let original = try await store.ingest(incoming(
            "a1", body: "helo", conversation: room, kind: .groupchat, sender: alice)).message
        let result = try await store.ingest(incoming(
            "a2", body: "hello", at: 5, replaces: "a1", conversation: room, kind: .groupchat, sender: alice))
        guard case .corrected = result else { return XCTFail("expected corrected, got \(result)") }
        await expect(try await fetch(original.id!).body, "hello")
    }

    func testPlainTextNeverReplacesEncryptedText() async throws {
        let original = try await store.ingest(incoming("m1", body: "secret", encrypted: true)).message
        let result = try await store.ingest(incoming("m2", body: "forged", at: 5, replaces: "m1"))
        guard case .duplicate = result else { return XCTFail("expected duplicate") }
        await expect(try await fetch(original.id!).body, "secret")

        let upgraded = try await store.ingest(incoming("m3", body: "secret 2", at: 6, replaces: "m1", encrypted: true))
        guard case .corrected = upgraded else { return XCTFail("expected corrected") }
        await expect(try await fetch(original.id!).body, "secret 2")
    }

    func testAnOlderVersionNeverReplacesANewerOne() async throws {
        let original = try await store.ingest(incoming("m1", body: "v0")).message
        _ = try await store.ingest(incoming("m3", body: "v2", at: 10, replaces: "m1"))
        _ = try await store.ingest(incoming("m2", body: "v1", at: 5, replaces: "m1"))
        await expect(try await fetch(original.id!).body, "v2")
    }

    func testACorrectionCannotBringBackARetractedMessage() async throws {
        let original = try await store.ingest(incoming("m1", serverId: "S1")).message
        _ = try await store.applyRetraction(
            accountId: account.id!, conversationJid: bob, targetId: "m1", senderJid: bob)
        _ = try await store.ingest(incoming("m2", body: "back", at: 5, replaces: "m1"))
        let stored = try await fetch(original.id!)
        XCTAssertTrue(stored.isRetracted)
        XCTAssertEqual(stored.body, "")
    }

    func testACorrectionReadsAnUndecryptableMessage() async throws {
        var unreadable = incoming("m1", body: "", encrypted: true)
        unreadable.decryptionFailed = true
        let original = try await store.ingest(unreadable).message
        _ = try await store.ingest(incoming("m2", body: "now readable", at: 5, replaces: "m1", encrypted: true))
        let stored = try await fetch(original.id!)
        XCTAssertEqual(stored.body, "now readable")
        XCTAssertFalse(stored.decryptionFailed)
    }

    func testAMessageWithAFileIsNotCorrected() async throws {
        let file = AttachmentDraft(url: "https://up.example.org/a.jpg", mimeType: "image/jpeg", fileName: "a.jpg")
        let original = try await store.ingest(incoming("m1", body: "", attachments: [file])).message
        let result = try await store.ingest(incoming("m2", body: "text", at: 5, replaces: "m1"))
        guard case .inserted = result else { return XCTFail("expected inserted") }
        await expect(try await fetch(original.id!).body, "")
    }

    func testReplayingACorrectionFromTheArchiveChangesNothing() async throws {
        let original = try await store.ingest(incoming("m1", body: "v0", serverId: "S1")).message
        _ = try await store.ingest(incoming("m2", body: "v1", at: 5, serverId: "S2", replaces: "m1"))
        let again = try await store.ingest(incoming("m2", body: "v1", at: 5, serverId: "S2", replaces: "m1"))
        XCTAssertEqual(again.message.id, original.id)
        await expect(try await fetch(original.id!).body, "v1")
        let rows = try await store.messageRows(conversationId: original.conversationId, myKey: "me@example.org")
        XCTAssertEqual(rows.count, 1)
    }

    func testAnEncryptedCorrectionThatCannotBeReadAgainIsRecognised() async throws {
        let original = try await store.ingest(incoming("m1", body: "v0", serverId: "S1", encrypted: true)).message
        _ = try await store.ingest(incoming("m2", body: "v1", at: 5, serverId: "S2", replaces: "m1", encrypted: true))
        XCTAssertTrue(store.hasMessage(accountId: account.id!, serverId: "S2", stanzaId: "m2", senderJid: bob))

        var unreadable = incoming("m2", body: "", at: 5, serverId: "S2", encrypted: true)
        unreadable.decryptionFailed = true
        let again = try await store.ingest(unreadable)
        guard case .duplicate = again else { return XCTFail("expected duplicate") }
        let rows = try await store.messageRows(conversationId: original.conversationId, myKey: "me@example.org")
        XCTAssertEqual(rows.map(\.message.body), ["v1"])
    }

    func testOurOwnCorrectionComingBackFromTheArchiveIsRecognised() async throws {
        let sent = try await sendAndConfirm("o1", body: "v0")
        try await store.editOutgoing(messageId: sent.id!, body: "v1", now: t0 + 10)
        let action = try await store.pendingActions(accountId: account.id!)[0].action
        XCTAssertTrue(store.hasMessage(
            accountId: account.id!, serverId: nil, stanzaId: action.stanzaId, senderJid: "me@example.org"))

        var copy = incoming(action.stanzaId, body: "", at: 10, serverId: "S9", encrypted: true, sender: "me@example.org")
        copy.direction = .outgoing
        copy.decryptionFailed = true
        let result = try await store.ingest(copy)
        guard case .duplicate = result else { return XCTFail("expected duplicate") }
        let rows = try await store.messageRows(conversationId: sent.conversationId, myKey: "me@example.org")
        XCTAssertEqual(rows.count, 1)
    }

    // MARK: Retractions received

    func testRetractionEmptiesTheMessageAndDropsWhatHangsFromIt() async throws {
        let file = AttachmentDraft(url: "https://up.example.org/a.jpg", localPath: "a1.jpg", mimeType: "image/jpeg")
        let original = try await store.ingest(incoming("m1", body: "", attachments: [file])).message
        _ = try await store.applyReactions(
            conversationId: original.conversationId, target: .stanzaId("m1"), senderKey: bob, emojis: ["👍"], at: t0)

        let result = try await store.applyRetraction(
            accountId: account.id!, conversationJid: bob, targetId: "m1", senderJid: bob)
        XCTAssertEqual(result, .retracted(messageId: original.id!, removedFiles: ["a1.jpg"]))

        let rows = try await store.messageRows(conversationId: original.conversationId, myKey: "me@example.org")
        XCTAssertTrue(rows[0].message.isRetracted)
        XCTAssertEqual(rows[0].message.body, "")
        XCTAssertTrue(rows[0].attachments.isEmpty)
        XCTAssertTrue(rows[0].reactions.isEmpty)
    }

    func testRetractionIsKeptOutOfSearch() async throws {
        let original = try await store.ingest(incoming("m1", body: "needle")).message
        _ = try await store.applyRetraction(accountId: account.id!, conversationJid: bob, targetId: "m1", senderJid: bob)
        await expect(try await store.search(accountId: account.id!, text: "needle").count, 0)
        await expect(try await fetch(original.id!).isRetracted, true)
    }

    func testOnlyTheSenderCanRetractAMessage() async throws {
        let original = try await store.ingest(incoming("m1")).message
        let result = try await store.applyRetraction(
            accountId: account.id!, conversationJid: bob, targetId: "m1", senderJid: "mallory@example.org")
        XCTAssertEqual(result, .ignored)
        await expect(try await fetch(original.id!).isRetracted, false)
    }

    func testAnUnknownOrRepeatedRetractionIsIgnored() async throws {
        _ = try await store.ingest(incoming("m1"))
        await expect(
            try await store.applyRetraction(accountId: account.id!, conversationJid: bob, targetId: "zzz", senderJid: bob),
            .ignored)
        _ = try await store.applyRetraction(accountId: account.id!, conversationJid: bob, targetId: "m1", senderJid: bob)
        await expect(
            try await store.applyRetraction(accountId: account.id!, conversationJid: bob, targetId: "m1", senderJid: bob),
            .ignored)
    }

    func testRetractingAnUnreadMessageLowersTheUnreadCount() async throws {
        _ = try await store.ingest(incoming("m1", at: 0))
        let second = try await store.ingest(incoming("m2", at: 1)).message
        _ = try await store.applyRetraction(accountId: account.id!, conversationJid: bob, targetId: "m2", senderJid: bob)
        let conversation = try await store.database.writer.read { try Conversation.fetchOne($0, key: second.conversationId)! }
        XCTAssertEqual(conversation.unreadCount, 1)
    }

    func testRetractingAReadMessageKeepsTheUnreadCount() async throws {
        let first = try await store.ingest(incoming("m1", at: 0)).message
        try await store.markRead(conversationId: first.conversationId)
        _ = try await store.ingest(incoming("m2", at: 1))
        _ = try await store.applyRetraction(accountId: account.id!, conversationJid: bob, targetId: "m1", senderJid: bob)
        let conversation = try await store.database.writer.read { try Conversation.fetchOne($0, key: first.conversationId)! }
        XCTAssertEqual(conversation.unreadCount, 1)
    }

    func testModerationAddressesTheRoomsId() async throws {
        let room = "team@rooms.example.org"
        let sender = "team@rooms.example.org/alice"
        let original = try await store.ingest(incoming(
            "alice-1", serverId: "S1", conversation: room, kind: .groupchat, sender: sender)).message
        let byNick = try await store.applyRetraction(
            accountId: account.id!, conversationJid: room, targetId: "alice-1", senderJid: nil)
        XCTAssertEqual(byNick, .ignored, "a moderator names the id the room assigned, not the one the sender chose")
        let result = try await store.applyRetraction(
            accountId: account.id!, conversationJid: room, targetId: "S1", senderJid: nil)
        XCTAssertEqual(result, .retracted(messageId: original.id!, removedFiles: []))
    }

    func testARetractionIsAuthorisedByTheOccupantIdNotByTheNickname() async throws {
        let room = "team@rooms.example.org"
        let alice = "\(room)/alice"
        let original = try await store.ingest(incoming(
            "a1", serverId: "S1", conversation: room, kind: .groupchat, sender: alice, occupantId: "occ-A")).message

        // Somebody else sat on the nickname after Alice left, with an id of their own or without any.
        for impostor in [OccupantKey.key(for: "occ-M"), alice] {
            let result = try await store.applyRetraction(
                accountId: account.id!, conversationJid: room, targetId: "a1", senderJid: impostor)
            XCTAssertEqual(result, .ignored, impostor)
        }
        await expect(try await fetch(original.id!).isRetracted, false)

        let result = try await store.applyRetraction(
            accountId: account.id!, conversationJid: room, targetId: "a1", senderJid: OccupantKey.key(for: "occ-A"))
        XCTAssertEqual(result, .retracted(messageId: original.id!, removedFiles: []))
    }

    func testARetractionByNicknameStillWorksInARoomThatGivesNoOccupantIds() async throws {
        let room = "team@rooms.example.org"
        let alice = "\(room)/alice"
        let original = try await store.ingest(incoming(
            "a1", serverId: "S1", conversation: room, kind: .groupchat, sender: alice)).message
        let byOccupant = try await store.applyRetraction(
            accountId: account.id!, conversationJid: room, targetId: "a1", senderJid: OccupantKey.key(for: "occ-M"))
        XCTAssertEqual(byOccupant, .ignored)
        let result = try await store.applyRetraction(
            accountId: account.id!, conversationJid: room, targetId: "a1", senderJid: alice)
        XCTAssertEqual(result, .retracted(messageId: original.id!, removedFiles: []))
    }

    func testATombstoneFromTheArchiveIsStoredEmptyAndRetracted() async throws {
        let result = try await store.ingest(incoming("m1", body: "", serverId: "S1", retracted: true))
        guard case .inserted(let message) = result else { return XCTFail("expected inserted") }
        XCTAssertTrue(message.isRetracted)
        XCTAssertEqual(message.body, "")
    }

    func testATombstoneRetractsAMessageStoredBefore() async throws {
        let original = try await store.ingest(incoming("m1", body: "oops", serverId: "S1")).message
        _ = try await store.ingest(incoming("m1", body: "", serverId: "S1", retracted: true))
        let stored = try await fetch(original.id!)
        XCTAssertTrue(stored.isRetracted)
        XCTAssertEqual(stored.body, "")
    }

    // MARK: Our own edits and deletions

    func testEditingASentMessageQueuesACorrection() async throws {
        let sent = try await sendAndConfirm("o1", body: "helo")
        try await store.editOutgoing(messageId: sent.id!, body: "  hello ", now: t0 + 60)

        let edited = try await fetch(sent.id!)
        XCTAssertEqual(edited.body, "hello")
        XCTAssertEqual(edited.editedAt, t0 + 60)
        let actions = try await store.pendingActions(accountId: account.id!)
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(actions[0].action.kind, .correction)
        XCTAssertEqual(actions[0].action.body, "hello")
        XCTAssertEqual(actions[0].targetStanzaId, "o1")
        XCTAssertEqual(actions[0].conversationJid, bob)
        XCTAssertNotEqual(actions[0].action.stanzaId, "o1", "the correction is a stanza of its own")
    }

    func testEditingAgainReplacesTheCorrectionStillWaiting() async throws {
        let sent = try await sendAndConfirm("o1", body: "v0")
        try await store.editOutgoing(messageId: sent.id!, body: "v1", now: t0 + 60)
        let first = try await store.pendingActions(accountId: account.id!)
        try await store.editOutgoing(messageId: sent.id!, body: "v2", now: t0 + 120)
        let second = try await store.pendingActions(accountId: account.id!)
        XCTAssertEqual(second.map(\.action.body), ["v2"])
        XCTAssertNotEqual(second[0].action.stanzaId, first[0].action.stanzaId)
    }

    func testEditingAMessageNotSentYetOnlyChangesItsText() async throws {
        let queued = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: bob, kind: .chat, myJid: "me@example.org",
            stanzaId: "o1", body: "helo", now: t0)
        try await store.editOutgoing(messageId: queued.id!, body: "hello")
        let stored = try await fetch(queued.id!)
        XCTAssertEqual(stored.body, "hello")
        XCTAssertNil(stored.editedAt)
        await expect(try await store.pendingActions(accountId: account.id!).isEmpty, true)
    }

    func testOnlyOurOwnTextCanBeEdited() async throws {
        let theirs = try await store.ingest(incoming("m1")).message
        await assertThrows(.notAllowed) { try await self.store.editOutgoing(messageId: theirs.id!, body: "x") }

        let sent = try await sendAndConfirm("o1")
        await assertThrows(.emptyBody) { try await self.store.editOutgoing(messageId: sent.id!, body: "  ") }
        await assertThrows(.notFound) { try await self.store.editOutgoing(messageId: 9999, body: "x") }

        let file = AttachmentDraft(url: "https://up.example.org/a.jpg", mimeType: "image/jpeg")
        let withFile = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: bob, kind: .chat, myJid: "me@example.org",
            stanzaId: "o2", body: "", attachments: [file], now: t0 + 1)
        await assertThrows(.notAllowed) { try await self.store.editOutgoing(messageId: withFile.id!, body: "x") }
    }

    func testRetractingASentMessageQueuesARetractionAndEmptiesIt() async throws {
        let sent = try await sendAndConfirm("o1", body: "oops", serverId: "S1")
        try await store.editOutgoing(messageId: sent.id!, body: "oops!", now: t0 + 10)
        let files = try await store.retractOutgoing(messageId: sent.id!, now: t0 + 20)
        XCTAssertTrue(files.isEmpty)

        let stored = try await fetch(sent.id!)
        XCTAssertTrue(stored.isRetracted)
        XCTAssertEqual(stored.body, "")
        let actions = try await store.pendingActions(accountId: account.id!)
        XCTAssertEqual(actions.map(\.action.kind), [.retraction], "the correction became pointless")
        XCTAssertEqual(actions[0].targetStanzaId, "o1")
        await assertThrows(.notAllowed) { try await self.store.retractOutgoing(messageId: sent.id!) }
    }

    func testRetractingAMessageThatNeverLeftRemovesIt() async throws {
        _ = try await sendAndConfirm("o0", body: "earlier")
        let file = AttachmentDraft(url: "", localPath: "pending.jpg", mimeType: "image/jpeg")
        let queued = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: bob, kind: .chat, myJid: "me@example.org",
            stanzaId: "o1", body: "", attachments: [file], now: t0 + 30)
        let files = try await store.retractOutgoing(messageId: queued.id!)
        XCTAssertEqual(files, ["pending.jpg"])
        let remaining = try await store.database.writer.read { try Message.fetchOne($0, key: queued.id!) }
        XCTAssertNil(remaining)
        await expect(try await store.pendingActions(accountId: account.id!).isEmpty, true)

        let list = try await store.database.writer.read {
            try Conversation.fetchOne($0, key: queued.conversationId)!
        }
        XCTAssertNotEqual(list.lastMessageId, queued.id, "the conversation points at the newest message left")
    }

    func testCompletedActionsAreForgotten() async throws {
        let sent = try await sendAndConfirm("o1")
        try await store.editOutgoing(messageId: sent.id!, body: "changed", now: t0 + 10)
        let pending = try await store.pendingActions(accountId: account.id!)
        try await store.completeAction(id: pending[0].action.id!)
        await expect(try await store.pendingActions(accountId: account.id!).isEmpty, true)
    }

    func testTheConversationListShowsWhetherTheLastMessageWasTakenBack() async throws {
        let sent = try await sendAndConfirm("o1", body: "oops")
        _ = try await store.retractOutgoing(messageId: sent.id!)
        var iterator = store.conversationListStream(accountId: account.id!).makeAsyncIterator()
        let items = try await iterator.next()
        XCTAssertEqual(items?.first?.lastIsRetracted, true)
        XCTAssertEqual(items?.first?.lastBody, "")
    }

    func testOnlyTheLastMessageWeSentCanBeEdited() async throws {
        let first = try await sendAndConfirm("o1", body: "one")
        let second = try await sendAndConfirm("o2", body: "two")
        _ = try await store.ingest(incoming("m1", at: 100))
        let rows = try await store.messageRows(conversationId: first.conversationId, myKey: "me@example.org")
        XCTAssertEqual(MessageRow.editableMessageId(in: rows), second.id)

        _ = try await store.retractOutgoing(messageId: second.id!)
        let afterDelete = try await store.messageRows(conversationId: first.conversationId, myKey: "me@example.org")
        XCTAssertEqual(MessageRow.editableMessageId(in: afterDelete), first.id, "a deleted message is skipped")
        XCTAssertNil(MessageRow.editableMessageId(in: []))
    }

    func testAMessageDeletedOrEditedWhileWaitingIsSeenByTheSender() async throws {
        let queued = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: bob, kind: .chat, myJid: "me@example.org",
            stanzaId: "o1", body: "helo", now: t0)
        try await store.editOutgoing(messageId: queued.id!, body: "hello")
        let edited = try await store.pendingBody(messageId: queued.id!)
        XCTAssertEqual(edited, "hello")

        _ = try await store.retractOutgoing(messageId: queued.id!)
        let deleted = try await store.pendingBody(messageId: queued.id!)
        XCTAssertNil(deleted)

        let sent = try await sendAndConfirm("o2")
        let alreadySent = try await store.pendingBody(messageId: sent.id!)
        XCTAssertNil(alreadySent, "a message that is out is not the outbox's any more")
    }

    private func expect<T: Equatable>(
        _ actual: @autoclosure () async throws -> T, _ expected: T, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            let value = try await actual()
            XCTAssertEqual(value, expected, file: file, line: line)
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
    }

    private func assertThrows<T>(
        _ expected: MessageActionError, file: StaticString = #filePath, line: UInt = #line,
        _ body: () async throws -> T
    ) async {
        do {
            _ = try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? MessageActionError, expected, file: file, line: line)
        }
    }
}
