import XCTest
@testable import MintzoCore

final class RoomsStoreTests: XCTestCase {
    private var store: ChatStore!
    private var accountId: Int64!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        accountId = try await store.upsertAccount(jid: "me@example.org").id!
    }

    private func groupMessage(
        _ stanzaId: String, from nick: String, serverId: String? = nil, at offset: TimeInterval = 0,
        direction: MessageDirection = .incoming
    ) -> IncomingMessage {
        IncomingMessage(
            accountId: accountId, conversationJid: "team@rooms.example.org", kind: .groupchat, stanzaId: stanzaId,
            serverId: serverId, senderJid: direction == .outgoing ? "me@example.org" : "team@rooms.example.org/\(nick)",
            senderNick: nick, direction: direction, body: "text \(stanzaId)", sentAt: t0 + offset)
    }

    func testSavingARoomCreatesItsConversation() async throws {
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: "team@rooms.example.org", nickname: "me", name: "Team"))
        let conversation = try await store.conversation(accountId: accountId, jid: "team@rooms.example.org", kind: .groupchat)
        XCTAssertEqual(conversation.title, "Team")
        let rooms = try await store.rooms(accountId: accountId)
        XCTAssertEqual(rooms.map(\.jid), ["team@rooms.example.org"])
        let nicknames = try await store.roomNicknames(accountId: accountId)
        XCTAssertEqual(nicknames, ["team@rooms.example.org": "me"])
    }

    func testRoomWithoutNameShowsItsLocalPart() async throws {
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: "team@rooms.example.org", nickname: "me"))
        let conversation = try await store.conversation(accountId: accountId, jid: "team@rooms.example.org", kind: .groupchat)
        XCTAssertEqual(conversation.title, "team")
    }

    func testDeletingARoomCanKeepOrDropItsHistory() async throws {
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: "team@rooms.example.org", nickname: "me"))
        _ = try await store.ingest(groupMessage("m1", from: "alice"))

        try await store.deleteRoom(accountId: accountId, jid: "team@rooms.example.org", deleteHistory: false)
        var rooms = try await store.rooms(accountId: accountId)
        XCTAssertTrue(rooms.isEmpty)
        var list = try await store.conversationListStream(accountId: accountId).first { _ in true } ?? []
        XCTAssertEqual(list.count, 1)

        try await store.saveRoom(RoomRecord(accountId: accountId, jid: "team@rooms.example.org", nickname: "me"))
        try await store.deleteRoom(accountId: accountId, jid: "team@rooms.example.org", deleteHistory: true)
        rooms = try await store.rooms(accountId: accountId)
        list = try await store.conversationListStream(accountId: accountId).first { _ in true } ?? []
        XCTAssertTrue(rooms.isEmpty)
        XCTAssertTrue(list.isEmpty)
    }

    func testOurReflectedMessageConfirmsTheRoomAcceptedItAndKeepsTheArchiveId() async throws {
        _ = try await store.queueOutgoing(
            accountId: accountId, conversationJid: "team@rooms.example.org", kind: .groupchat, myJid: "me@example.org",
            stanzaId: "out1", body: "text out1", now: t0)
        let result = try await store.ingest(groupMessage("out1", from: "me", serverId: "S9", at: 1, direction: .outgoing))
        guard case .merged(let merged) = result else { return XCTFail("expected a merge, got \(result)") }
        XCTAssertEqual(merged.status, .sent, "a room cannot tell who read it, so one check is all we can show")
        XCTAssertEqual(merged.serverId, "S9")
    }

    func testRoomHistoryAnchors() async throws {
        _ = try await store.ingest(groupMessage("a", from: "alice", serverId: "A1", at: 0))
        _ = try await store.ingest(groupMessage("b", from: "bob", serverId: "A2", at: 10))
        _ = try await store.ingest(groupMessage("c", from: "bob", at: 20))
        let newest = try await store.newestArchiveId(accountId: accountId, conversationJid: "team@rooms.example.org")
        let oldest = try await store.oldestArchiveId(accountId: accountId, conversationJid: "team@rooms.example.org")
        let date = try await store.newestMessageDate(accountId: accountId, conversationJid: "team@rooms.example.org")
        XCTAssertEqual(newest, "A2")
        XCTAssertEqual(oldest, "A1")
        XCTAssertEqual(date, t0 + 20)
    }

    func testSubjectUpdate() async throws {
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: "team@rooms.example.org", nickname: "me"))
        try await store.setRoomSubject(accountId: accountId, jid: "team@rooms.example.org", "Planning")
        let conversation = try await store.conversation(accountId: accountId, jid: "team@rooms.example.org", kind: .groupchat)
        XCTAssertEqual(conversation.subject, "Planning")
    }

    // MARK: Bookmarks

    func testFullBookmarkListAddsJoinsAndRemoves() async throws {
        try await store.saveRoom(RoomRecord(
            accountId: accountId, jid: "old@rooms.example.org", nickname: "me", isBookmarked: true))
        try await store.saveRoom(RoomRecord(
            accountId: accountId, jid: "local@rooms.example.org", nickname: "me", isBookmarked: false))

        let result = try await store.syncBookmarks(
            accountId: accountId,
            bookmarks: [
                RoomBookmark(jid: "Team@rooms.example.org", name: "Team", nickname: "martin", autojoin: true),
                RoomBookmark(jid: "quiet@rooms.example.org", autojoin: false),
            ],
            isFullList: true, defaultNickname: "me", now: t0)

        XCTAssertEqual(result.toJoin.map(\.jid), ["team@rooms.example.org"])
        XCTAssertEqual(result.removed.map(\.jid), ["old@rooms.example.org"])
        let jids = try await store.rooms(accountId: accountId).map(\.jid).sorted()
        XCTAssertEqual(jids, ["local@rooms.example.org", "quiet@rooms.example.org", "team@rooms.example.org"])
        let team = try await store.room(accountId: accountId, jid: "team@rooms.example.org")
        XCTAssertEqual(team?.nickname, "martin")
        XCTAssertEqual(team?.isBookmarked, true)
        let quiet = try await store.room(accountId: accountId, jid: "quiet@rooms.example.org")
        XCTAssertEqual(quiet?.nickname, "me", "a bookmark without a nickname uses the default one")
    }

    func testBookmarkNameDoesNotReplaceTheNameTheRoomAnnounces() async throws {
        let jid = "team@rooms.example.org"
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: jid, nickname: "me", name: "Team Chat"))

        for name in ["team", nil, "   "] {
            _ = try await store.syncBookmarks(
                accountId: accountId, bookmarks: [RoomBookmark(jid: jid, name: name, autojoin: true)],
                isFullList: true, defaultNickname: "me", now: t0)
            let room = try await store.room(accountId: accountId, jid: jid)
            XCTAssertEqual(room?.name, "Team Chat", "bookmark name \(String(describing: name))")
            let conversation = try await store.conversation(accountId: accountId, jid: jid, kind: .groupchat)
            XCTAssertEqual(conversation.title, "Team Chat", "bookmark name \(String(describing: name))")
        }
    }

    func testBookmarkNameIsUsedWhenTheRoomHasNone() async throws {
        let jid = "team@rooms.example.org"
        _ = try await store.syncBookmarks(
            accountId: accountId, bookmarks: [RoomBookmark(jid: jid, name: "Team", autojoin: false)],
            isFullList: true, defaultNickname: "me", now: t0)
        let created = try await store.room(accountId: accountId, jid: jid)
        XCTAssertEqual(created?.name, "Team")
        let createdTitle = try await store.conversation(accountId: accountId, jid: jid, kind: .groupchat).title
        XCTAssertEqual(createdTitle, "Team")

        // A room saved without a name only has the address for a title; the bookmark can name it.
        let other = "other@rooms.example.org"
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: other, nickname: "me"))
        _ = try await store.syncBookmarks(
            accountId: accountId, bookmarks: [RoomBookmark(jid: other, name: "Other", autojoin: false)],
            isFullList: false, defaultNickname: "me", now: t0)
        let otherTitle = try await store.conversation(accountId: accountId, jid: other, kind: .groupchat).title
        XCTAssertEqual(otherTitle, "Other")
    }

    func testTheKindOfARoomIsRememberedAndShownInTheList() async throws {
        let open = "news@rooms.example.org"
        let team = "team@rooms.example.org"
        let unknown = "new@rooms.example.org"
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: open, nickname: "me", kind: .channel))
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: team, nickname: "me"))
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: unknown, nickname: "me"))
        try await store.setRoomKind(accountId: accountId, jid: team, .group)
        _ = try await store.conversation(accountId: accountId, jid: "bob@example.org", kind: .chat)

        let items = try await store.conversationListStream(accountId: accountId).first { _ in true } ?? []
        func kind(_ jid: String) -> RoomKind? { items.first { $0.conversation.jid == jid }?.roomKind }
        XCTAssertEqual(kind(open), .channel)
        XCTAssertEqual(kind(team), .group)
        XCTAssertNil(kind(unknown))
        XCTAssertNil(kind("bob@example.org"))

        func shown(_ filter: ConversationFilter) -> Set<String> {
            Set(items.filter { $0.isShown(by: filter) }.map(\.conversation.jid))
        }
        XCTAssertEqual(shown(.all).count, 4)
        XCTAssertEqual(shown(.chats), ["bob@example.org"])
        XCTAssertEqual(shown(.groups), [team, unknown])
        XCTAssertEqual(shown(.channels), [open])

        // Saving the room again (a bookmark change, a rename) keeps what it said it is.
        var record = try await store.room(accountId: accountId, jid: open)!
        record.name = "News"
        try await store.saveRoom(record)
        let kept = try await store.room(accountId: accountId, jid: open)
        XCTAssertEqual(kept?.kind, .channel)
    }

    func testARoomIsAChannelOnlyWhenAnyoneCanEnterAndItIsListed() {
        XCTAssertEqual(RoomKind.classify(isMembersOnly: false, isListed: true), .channel)
        XCTAssertEqual(RoomKind.classify(isMembersOnly: true, isListed: true), .group)
        XCTAssertEqual(RoomKind.classify(isMembersOnly: true, isListed: false), .group)
        XCTAssertEqual(RoomKind.classify(isMembersOnly: false, isListed: false), .group)
    }

    func testBookmarkNotificationsAreIncremental() async throws {
        try await store.saveRoom(RoomRecord(
            accountId: accountId, jid: "keep@rooms.example.org", nickname: "me", isBookmarked: true))
        try await store.saveRoom(RoomRecord(
            accountId: accountId, jid: "gone@rooms.example.org", nickname: "me", isBookmarked: true))

        let result = try await store.syncBookmarks(
            accountId: accountId, bookmarks: [RoomBookmark(jid: "keep@rooms.example.org", autojoin: true)],
            isFullList: false, retracted: ["gone@rooms.example.org"], defaultNickname: "me")
        XCTAssertEqual(result.removed.map(\.jid), ["gone@rooms.example.org"])
        XCTAssertTrue(result.toJoin.isEmpty, "keep was already set to join")
        let kept = try await store.rooms(accountId: accountId).map(\.jid)
        XCTAssertEqual(kept, ["keep@rooms.example.org"])
    }

    // MARK: Invitations

    func testInvitations() async throws {
        let invitation = RoomInvitation(
            accountId: accountId, roomJid: "team@rooms.example.org", inviter: "bob@example.org", receivedAt: t0)
        try await store.saveInvitation(invitation)
        var pending = try await store.invitations(accountId: accountId)
        XCTAssertEqual(pending, [invitation])

        try await store.removeInvitation(accountId: accountId, roomJid: "team@rooms.example.org")
        pending = try await store.invitations(accountId: accountId)
        XCTAssertTrue(pending.isEmpty)

        try await store.saveRoom(RoomRecord(accountId: accountId, jid: "team@rooms.example.org", nickname: "me"))
        try await store.saveInvitation(invitation)
        pending = try await store.invitations(accountId: accountId)
        XCTAssertTrue(pending.isEmpty, "an invitation to a room we are already in is pointless")
    }

    // MARK: Room members (for end-to-end encryption)

    func testRoomMembersAreRememberedPerNickname() async throws {
        let room = "team@rooms.example.org"
        try await store.rememberRoomMembers(accountId: accountId, roomJid: room, members: ["alice": "alice@example.org"])
        try await store.rememberRoomMembers(
            accountId: accountId, roomJid: room, members: ["alice": "alice2@example.org", "bob": "bob@example.org"])
        try await store.rememberRoomMembers(
            accountId: accountId, roomJid: "other@rooms.example.org", members: ["carol": "carol@example.org"])
        let members = try await store.roomMembers(accountId: accountId)
        XCTAssertEqual(members[room], ["alice": "alice2@example.org", "bob": "bob@example.org"], "a nickname taken over is overwritten")
        XCTAssertEqual(members["other@rooms.example.org"], ["carol": "carol@example.org"])
    }

    func testForgettingARoomForgetsItsMembers() async throws {
        let room = "team@rooms.example.org"
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: room, nickname: "me"))
        try await store.rememberRoomMembers(accountId: accountId, roomJid: room, members: ["alice": "alice@example.org"])
        try await store.deleteRoom(accountId: accountId, jid: room, deleteHistory: false)
        let members = try await store.roomMembers(accountId: accountId)
        XCTAssertTrue(members.isEmpty)
    }
}
