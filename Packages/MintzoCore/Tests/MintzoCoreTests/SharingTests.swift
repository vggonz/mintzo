import XCTest

@testable import MintzoCore

final class SharePlannerTests: XCTestCase {
    private func file(_ name: String, mb: Int64? = 1) -> AttachmentDraft {
        AttachmentDraft(url: "", localPath: name, fileName: name, byteSize: mb.map { $0 * 1024 * 1024 })
    }

    private func texts(_ plan: PlannedShare) -> [String] {
        plan.messages.compactMap { if case .text(let text) = $0.payload { text } else { nil } }
    }

    func testFilesGoFirstThenTheTextAndThenTheNote() {
        let plan = SharePlanner.plan(
            SharedContent(files: [file("a"), file("b")], texts: ["look"], note: "my note"), encrypted: false)
        let kinds = plan.messages.map { message -> String in
            switch message.payload {
            case .file(let draft): return draft.fileName ?? ""
            case .text(let text): return text
            }
        }
        XCTAssertEqual(kinds, ["a", "b", "look", "my note"])
        XCTAssertTrue(plan.sendsEverythingNow)
    }

    func testTextAndLinkBecomeOneMessage() {
        XCTAssertEqual(
            texts(SharePlanner.plan(SharedContent(texts: ["Nice page"], links: ["https://example.org/x"]), encrypted: false)),
            ["Nice page\nhttps://example.org/x"])
    }

    func testALinkAlreadyInTheTextIsNotRepeated() {
        XCTAssertEqual(
            texts(SharePlanner.plan(SharedContent(texts: ["see https://example.org/x"], links: ["https://example.org/x"]), encrypted: false)),
            ["see https://example.org/x"])
        XCTAssertEqual(
            texts(SharePlanner.plan(SharedContent(texts: [" a ", "a", "b"]), encrypted: false)), ["a\nb"])
    }

    func testBlankTextsAndNotesAreIgnored() {
        let plan = SharePlanner.plan(SharedContent(texts: ["  \n"], note: "   "), encrypted: false)
        XCTAssertTrue(plan.isEmpty)
    }

    func testAtMostTenFilesAreSentAndTheRestIsCounted() {
        let plan = SharePlanner.plan(SharedContent(files: (0..<13).map { file("f\($0)", mb: 1) }), encrypted: false)
        XCTAssertEqual(plan.messages.count, SharePlanner.maxFiles)
        XCTAssertEqual(plan.omittedFiles, 3)
    }

    func testEncryptedFilesAreHeldToASmallerLimit() {
        let big = file("video", mb: 30)
        XCTAssertTrue(SharePlanner.plan(SharedContent(files: [big]), encrypted: false).sendsEverythingNow)
        XCTAssertEqual(SharePlanner.plan(SharedContent(files: [big]), encrypted: true).queuedCount, 1)
    }

    func testOnceOneMessageWaitsEverythingAfterItWaits() {
        let plan = SharePlanner.plan(
            SharedContent(files: [file("a"), file("huge", mb: 80), file("c")], texts: ["hello"], note: "n"), encrypted: false)
        XCTAssertEqual(plan.messages.map(\.sendsNow), [true, false, false, false, false])
    }

    func testTheTotalSentDirectlyIsCapped() {
        let files = (0..<4).map { file("f\($0)", mb: 20) }
        XCTAssertEqual(
            SharePlanner.plan(SharedContent(files: files), encrypted: false).messages.map(\.sendsNow),
            [true, true, true, false])
    }

    func testAFileOfUnknownSizeIsQueued() {
        let plan = SharePlanner.plan(SharedContent(files: [file("a", mb: nil)], texts: ["x"]), encrypted: false)
        XCTAssertEqual(plan.messages.map(\.sendsNow), [false, false])
    }

    func testATextThatIsTooLongIsSkippedAndFlagged() {
        let plan = SharePlanner.plan(
            SharedContent(texts: [String(repeating: "x", count: SharePlanner.maxTextLength + 1)], note: "kept"), encrypted: false)
        XCTAssertTrue(plan.skippedLongText)
        XCTAssertEqual(texts(plan), ["kept"])
    }
}

final class SharedTextTests: XCTestCase {
    func testUTF8IsReadAndItsMarkIsDropped() {
        XCTAssertEqual(SharedText.decode(Data("Zer moduz? ñ 🙂".utf8)), "Zer moduz? ñ 🙂")
        XCTAssertEqual(SharedText.decode(Data([0xEF, 0xBB, 0xBF] + Array("log".utf8))), "log")
    }

    func testUTF16IsReadByItsByteOrderMark() throws {
        let little = try XCTUnwrap("hola".data(using: .utf16LittleEndian))
        XCTAssertEqual(SharedText.decode(Data([0xFF, 0xFE]) + little), "hola")
        let big = try XCTUnwrap("hola".data(using: .utf16BigEndian))
        XCTAssertEqual(SharedText.decode(Data([0xFE, 0xFF]) + big), "hola")
    }

    func testBytesThatAreNotTextGiveNothing() {
        XCTAssertNil(SharedText.decode(Data()))
        XCTAssertNil(SharedText.decode(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])))
        XCTAssertNil(SharedText.decode(Data([0x61, 0x00, 0x62])))
    }
}

final class EncryptionPolicyTests: XCTestCase {
    private func encrypts(
        supports: Bool = true, enabled: Bool = false, pinned: Bool = false, byDefault: Bool = true, peer: OMEMOPeerStatus?
    ) -> Bool {
        EncryptionPolicy.shouldEncrypt(
            supportsOMEMO: supports, omemoEnabled: enabled, omemoPinned: pinned, usesByDefault: byDefault, peer: peer)
    }

    func testAConversationAlreadyEncryptedStaysEncrypted() {
        XCTAssertTrue(encrypts(enabled: true, peer: nil))
        XCTAssertTrue(encrypts(enabled: true, pinned: true, peer: .unavailable))
    }

    func testWithoutOMEMOSupportNothingIsEncrypted() {
        XCTAssertFalse(encrypts(supports: false, enabled: true, peer: .available))
        XCTAssertFalse(encrypts(supports: false, peer: .available))
    }

    func testNewConversationsAreEncryptedWhenTheContactCanReadIt() {
        XCTAssertTrue(encrypts(peer: .available))
        XCTAssertFalse(encrypts(peer: .unavailable))
    }

    func testAnUnknownAnswerCountsAsEncrypted() {
        XCTAssertTrue(encrypts(peer: .unknown))
    }

    func testTheUsersChoiceAndTheDefaultAreRespected() {
        XCTAssertFalse(encrypts(pinned: true, peer: .available))
        XCTAssertFalse(encrypts(byDefault: false, peer: .available))
    }

    func testThePeerIsOnlyAskedWhenItMatters() {
        func needs(_ supports: Bool = true, _ enabled: Bool = false, _ pinned: Bool = false, _ byDefault: Bool = true) -> Bool {
            EncryptionPolicy.needsPeerStatus(
                supportsOMEMO: supports, omemoEnabled: enabled, omemoPinned: pinned, usesByDefault: byDefault)
        }
        XCTAssertTrue(needs())
        XCTAssertFalse(needs(true, true))
        XCTAssertFalse(needs(true, false, true))
        XCTAssertFalse(needs(true, false, false, false))
    }
}

final class ShareTargetsTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    private func message(_ jid: String, kind: ConversationKind = .chat, at offset: TimeInterval) -> IncomingMessage {
        IncomingMessage(
            accountId: account.id!, conversationJid: jid, kind: kind, stanzaId: "\(jid)-\(offset)", senderJid: jid,
            direction: .incoming, body: "hi", sentAt: t0 + offset, countsAsUnread: true)
    }

    func testConversationsComeByRecentActivityThenContactsThenOneself() async throws {
        let id = account.id!
        _ = try await store.ingest(message("old@example.org", at: 0))
        _ = try await store.ingest(message("new@example.org", at: 100))
        _ = try await store.ingest(message("room@muc.example.org", kind: .groupchat, at: 200))
        try await store.upsertContact(Contact(accountId: id, jid: "zed@example.org", name: "Zed", subscription: .both))
        try await store.upsertContact(Contact(accountId: id, jid: "amy@example.org", name: "Amy", subscription: .to))
        try await store.upsertContact(Contact(accountId: id, jid: "stranger@example.org", subscription: .none))

        let targets = try await store.shareTargets(accountId: id)
        XCTAssertEqual(
            targets.map(\.jid),
            [
                "room@muc.example.org", "new@example.org", "old@example.org", "amy@example.org", "zed@example.org",
                "me@example.org",
            ])
        XCTAssertEqual(targets.map(\.isSelf), [false, false, false, false, false, true])
        XCTAssertEqual(targets.map(\.isGroup), [true, false, false, false, false, false])
    }

    func testGroupsAreOfferedLikeChatsUnderTheirOwnName() async throws {
        let id = account.id!
        _ = try await store.ingest(message("bob@example.org", at: 0))
        _ = try await store.conversation(accountId: id, jid: "team@muc.example.org", kind: .groupchat, title: "Team")
        let bare = try await store.conversation(accountId: id, jid: "bare@muc.example.org", kind: .groupchat)
        try await store.setPinned(conversationId: bare.id!, true)
        // A contact that happens to share the address does not rename the room.
        try await store.upsertContact(Contact(accountId: id, jid: "team@muc.example.org", name: "Not a room"))

        let targets = try await store.shareTargets(accountId: id)
        XCTAssertEqual(targets.first?.jid, "bare@muc.example.org")
        XCTAssertEqual(targets.first?.title, "bare@muc.example.org")
        let team = try XCTUnwrap(targets.first { $0.jid == "team@muc.example.org" })
        XCTAssertEqual(team.title, "Team")
        XCTAssertEqual(team.kind, .groupchat)
        XCTAssertNil(team.avatarHash)
        XCTAssertEqual(targets.first { $0.jid == "bob@example.org" }?.kind, .chat)
    }

    func testRoutesFollowTheKindAndTheRoomRecord() {
        let room = RoomRecord(accountId: 1, jid: "team@muc.example.org", nickname: "me", password: "secret")
        XCTAssertEqual(ShareRoute.route(kind: .chat, room: nil), .direct)
        XCTAssertEqual(ShareRoute.route(kind: .groupchat, room: room), .joinRoom(nickname: "me", password: "secret"))
        XCTAssertEqual(ShareRoute.route(kind: .groupchat, room: nil), .queueOnly)
        var unnamed = room
        unnamed.nickname = ""
        XCTAssertEqual(ShareRoute.route(kind: .groupchat, room: unnamed), .queueOnly)
    }

    func testTitlesFollowTheRosterThenThePublishedName() async throws {
        let id = account.id!
        _ = try await store.ingest(message("bob@example.org", at: 0))
        _ = try await store.ingest(message("eve@example.org", at: 1))
        try await store.upsertContact(Contact(accountId: id, jid: "bob@example.org", name: "Bobby", subscription: .both))
        try await store.setPeerName(accountId: id, jid: "eve@example.org", name: "Eve Online")

        let titles = Dictionary(uniqueKeysWithValues: try await store.shareTargets(accountId: id).map { ($0.jid, $0.title) })
        XCTAssertEqual(titles["bob@example.org"], "Bobby")
        XCTAssertEqual(titles["eve@example.org"], "Eve Online")
    }

    func testPinnedConversationsComeFirstAndAvatarsAreIncluded() async throws {
        let id = account.id!
        _ = try await store.ingest(message("old@example.org", at: 0))
        _ = try await store.ingest(message("new@example.org", at: 100))
        let old = try await store.conversation(accountId: id, jid: "old@example.org", kind: .chat)
        try await store.setPinned(conversationId: old.id!, true)
        let hash = String(repeating: "ab", count: 20)
        _ = try await store.setAvatar(accountId: id, jid: "old@example.org", hash: hash)

        let targets = try await store.shareTargets(accountId: id)
        XCTAssertEqual(targets.first?.jid, "old@example.org")
        XCTAssertEqual(targets.first?.avatarHash, hash)
        XCTAssertNil(targets.last?.avatarHash)
    }

    func testTheOwnChatAppearsOnceWithoutConversation() async throws {
        let id = account.id!
        try await store.upsertContact(Contact(accountId: id, jid: "me@example.org", subscription: .both))
        let targets = try await store.shareTargets(accountId: id)
        XCTAssertEqual(targets.map(\.jid), ["me@example.org"])
        XCTAssertEqual(targets.first?.isSelf, true)
    }
}
