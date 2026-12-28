import XCTest

@testable import MintzoCore

final class MediaLibraryTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    private func candidate(
        mime: String = "image/jpeg", localPath: String? = "a.jpg", incoming: Bool = true, choice: Bool? = nil,
        savedAt: Date? = nil
    ) -> LibrarySaveCandidate {
        LibrarySaveCandidate(
            attachment: Attachment(
                messageId: 1, url: "https://up.example.org/a", localPath: localPath, mimeType: mime,
                savedToLibraryAt: savedAt),
            isIncoming: incoming, conversationChoice: choice)
    }

    private func receive(
        _ stanzaId: String, mime: String = "image/jpeg", direction: MessageDirection = .incoming,
        from jid: String = "bob@example.org"
    ) async throws -> (conversationId: Int64, attachmentId: Int64) {
        let message = IncomingMessage(
            accountId: account.id!, conversationJid: jid, kind: .chat, stanzaId: stanzaId, serverId: nil,
            senderJid: direction == .outgoing ? "me@example.org" : jid, direction: direction, body: "",
            sentAt: t0, attachments: [AttachmentDraft(url: "https://up.example.org/\(stanzaId)", mimeType: mime)])
        let result = try await store.ingest(message)
        let rows = try await store.messageRows(conversationId: result.message.conversationId, myKey: "me")
        let attachment = try XCTUnwrap(rows.first { $0.message.stanzaId == stanzaId }?.attachments.first)
        try await store.setAttachmentLocalPath(id: attachment.id!, localPath: "\(stanzaId).bin")
        return (result.message.conversationId, attachment.id!)
    }

    private func stored(_ attachmentId: Int64) async throws -> LibrarySaveCandidate {
        let found = try await store.librarySaveCandidate(attachmentId: attachmentId)
        return try XCTUnwrap(found)
    }

    func testSettingsDecideUnlessTheConversationChoseItsOwn() {
        XCTAssertFalse(candidate().isWanted(settingsOn: false))
        XCTAssertTrue(candidate().isWanted(settingsOn: true))
        XCTAssertTrue(candidate(choice: true).isWanted(settingsOn: false))
        // Switching it off for one chat holds even when Settings has it on.
        XCTAssertFalse(candidate(choice: false).isWanted(settingsOn: true))
    }

    func testOnlyPhotosAndVideosReceivedAndStillToSaveAreWanted() {
        XCTAssertTrue(candidate(mime: "video/mp4").isWanted(settingsOn: true))
        XCTAssertTrue(candidate(mime: "image/gif").isWanted(settingsOn: true))
        XCTAssertFalse(candidate(mime: "audio/ogg").isWanted(settingsOn: true))
        XCTAssertFalse(candidate(mime: "application/pdf").isWanted(settingsOn: true))
        XCTAssertFalse(candidate(incoming: false).isWanted(settingsOn: true))
        XCTAssertFalse(candidate(localPath: nil).isWanted(settingsOn: true))
        XCTAssertFalse(candidate(savedAt: t0).isWanted(settingsOn: true))
    }

    func testTheChoiceOfAConversationIsKeptAndCanBeClearedWithoutTouchingTheOthers() async throws {
        let first = try await receive("m1")
        let other = try await receive("m3", from: "carol@example.org")
        var found = try await stored(first.attachmentId)
        XCTAssertNil(found.conversationChoice)

        try await store.setSavesMedia(conversationId: first.conversationId, true)
        found = try await stored(first.attachmentId)
        XCTAssertEqual(found.conversationChoice, true)
        XCTAssertTrue(found.isWanted(settingsOn: false))
        let untouched = try await stored(other.attachmentId)
        XCTAssertNil(untouched.conversationChoice)
        XCTAssertFalse(untouched.isWanted(settingsOn: false))

        // Choosing "no" is a choice too, and is not the same as following Settings.
        try await store.setSavesMedia(conversationId: first.conversationId, false)
        found = try await stored(first.attachmentId)
        XCTAssertEqual(found.conversationChoice, false)
        XCTAssertFalse(found.isWanted(settingsOn: true))

        try await store.setSavesMedia(conversationId: first.conversationId, nil)
        found = try await stored(first.attachmentId)
        XCTAssertNil(found.conversationChoice)
        XCTAssertTrue(found.isWanted(settingsOn: true))
    }

    func testAFileSavedOnceIsNotSavedAgainWhenFreedAndFetchedAgain() async throws {
        let first = try await receive("m1")
        var found = try await stored(first.attachmentId)
        XCTAssertTrue(found.isWanted(settingsOn: true))

        try await store.markSavedToLibrary(attachmentId: first.attachmentId, at: t0)
        _ = try await store.freeLocalFiles(attachmentIds: [first.attachmentId], now: t0)
        try await store.setAttachmentLocalPath(id: first.attachmentId, localPath: "again.bin")

        found = try await stored(first.attachmentId)
        XCTAssertEqual(found.attachment.savedToLibraryAt, t0)
        XCTAssertEqual(found.attachment.localPath, "again.bin")
        XCTAssertFalse(found.isWanted(settingsOn: true))
    }

    func testWhatWeSendIsNotAskedToBeSaved() async throws {
        let sent = try await receive("m2", direction: .outgoing)
        let found = try await stored(sent.attachmentId)
        XCTAssertFalse(found.isIncoming)
        XCTAssertFalse(found.isWanted(settingsOn: true))
    }
}
