import XCTest

@testable import MintzoCore

final class NotificationKindsTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let room = "team@rooms.example.org"

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    private func message(
        _ stanzaId: String, serverId: String? = nil, body: String = "hello", direction: MessageDirection = .incoming,
        in conversation: String = "bob@example.org", kind: ConversationKind = .chat, replyTo: String? = nil,
        attachments: [AttachmentDraft] = []
    ) -> IncomingMessage {
        IncomingMessage(
            accountId: account.id!, conversationJid: conversation, kind: kind, stanzaId: stanzaId, serverId: serverId,
            senderJid: direction == .outgoing ? "me@example.org" : conversation, direction: direction, body: body,
            sentAt: t0, replyToStanzaId: replyTo, attachments: attachments)
    }

    // MARK: Which messages alert

    func testAMentionOrAReplyAlertsEvenWhenNewMessagesAreOff() {
        let mention = NoticeTraits(isMention: true)
        let reply = NoticeTraits(isReply: true)
        let plain = NoticeTraits()

        let onlyMentions: NotificationKinds = [.mentions]
        XCTAssertTrue(onlyMentions.alerts(forMessageWith: mention))
        XCTAssertFalse(onlyMentions.alerts(forMessageWith: reply))
        XCTAssertFalse(onlyMentions.alerts(forMessageWith: plain))

        let onlyReplies: NotificationKinds = [.replies, .reactions]
        XCTAssertTrue(onlyReplies.alerts(forMessageWith: reply))
        XCTAssertFalse(onlyReplies.alerts(forMessageWith: mention))

        // Whatever the message is, new messages being on lets it through.
        XCTAssertTrue(NotificationKinds.messages.alerts(forMessageWith: plain))
        XCTAssertFalse(NotificationKinds([]).alerts(forMessageWith: NoticeTraits(isMention: true, isReply: true)))
    }

    func testTheKindsOfAConversationOverrideSettingsOnlyWhenChosen() {
        XCTAssertEqual(ConversationAlertSettings().effectiveKinds(global: .all), .all)
        XCTAssertEqual(
            ConversationAlertSettings(kinds: [.mentions]).effectiveKinds(global: .all), [.mentions])
        // Choosing nothing is a choice too, and is not the same as following Settings.
        XCTAssertEqual(ConversationAlertSettings(kinds: []).effectiveKinds(global: .all), [])
    }

    // MARK: What a message is

    func testAMentionOnlyCountsInAGroup() async throws {
        let text = "hey @me, lunch?"
        let inGroup = try await store.noticeTraits(
            of: message("g1", body: text, in: room, kind: .groupchat), ownNickname: "me")
        XCTAssertTrue(inGroup.isMention)
        let elsewhere = try await store.noticeTraits(
            of: message("g2", body: "hey @someone else", in: room, kind: .groupchat), ownNickname: "me")
        XCTAssertFalse(elsewhere.isMention)
        let direct = try await store.noticeTraits(of: message("c1", body: text), ownNickname: nil)
        XCTAssertFalse(direct.isMention)
        let withoutNickname = try await store.noticeTraits(
            of: message("g3", body: text, in: room, kind: .groupchat), ownNickname: nil)
        XCTAssertFalse(withoutNickname.isMention)
    }

    func testAReplyAnswersAMessageOfOursByItsStanzaIdOrItsServerId() async throws {
        _ = try await store.ingest(message("mine", direction: .outgoing))
        _ = try await store.ingest(message("theirs"))
        _ = try await store.ingest(message("room-mine", serverId: "S-room", direction: .outgoing, in: room, kind: .groupchat))

        let toMine = try await store.noticeTraits(of: message("r1", replyTo: "mine"), ownNickname: nil)
        XCTAssertTrue(toMine.isReply)
        let toTheirs = try await store.noticeTraits(of: message("r2", replyTo: "theirs"), ownNickname: nil)
        XCTAssertFalse(toTheirs.isReply)
        let toUnknown = try await store.noticeTraits(of: message("r3", replyTo: "nothing"), ownNickname: nil)
        XCTAssertFalse(toUnknown.isReply)
        let plain = try await store.noticeTraits(of: message("r4"), ownNickname: nil)
        XCTAssertFalse(plain.isReply)

        let inRoom = try await store.noticeTraits(
            of: message("r5", in: room, kind: .groupchat, replyTo: "S-room"), ownNickname: "me")
        XCTAssertTrue(inRoom.isReply)
        // The message answered has to be of this conversation.
        let acrossChats = try await store.noticeTraits(of: message("r6", replyTo: "S-room"), ownNickname: nil)
        XCTAssertFalse(acrossChats.isReply)
    }

    // MARK: Per conversation

    func testTheKindsOfAConversationAreKeptAndCanBeClearedAndMuteIsSeparate() async throws {
        let conversation = try await store.ingest(message("m1")).message.conversationId
        var settings = try await store.alertSettings(accountId: account.id!, jid: "bob@example.org", now: t0)
        XCTAssertEqual(settings, ConversationAlertSettings(isMuted: false, kinds: nil))

        try await store.setNotificationKinds(conversationId: conversation, [.mentions, .reactions])
        try await store.setMuted(conversationId: conversation, until: t0.addingTimeInterval(60))
        settings = try await store.alertSettings(accountId: account.id!, jid: "bob@example.org", now: t0)
        XCTAssertEqual(settings, ConversationAlertSettings(isMuted: true, kinds: [.mentions, .reactions]))
        settings = try await store.alertSettings(accountId: account.id!, jid: "bob@example.org", now: t0.addingTimeInterval(120))
        XCTAssertFalse(settings.isMuted)

        try await store.setNotificationKinds(conversationId: conversation, [])
        settings = try await store.alertSettings(accountId: account.id!, jid: "bob@example.org", now: t0)
        XCTAssertEqual(settings.kinds, [])
        try await store.setNotificationKinds(conversationId: conversation, nil)
        settings = try await store.alertSettings(accountId: account.id!, jid: "bob@example.org", now: t0)
        XCTAssertNil(settings.kinds)

        let unknown = try await store.alertSettings(accountId: account.id!, jid: "nobody@example.org", now: t0)
        XCTAssertEqual(unknown, ConversationAlertSettings())
    }

    // MARK: Icon badge

    func testTheBadgeCountsOnlyWhatTheKindsInForceAlert() async throws {
        let accountId = account.id!
        try await store.saveRoom(RoomRecord(accountId: accountId, jid: room, nickname: "me"))
        _ = try await store.ingest(message("mine", direction: .outgoing))
        for id in ["p1", "p2"] { _ = try await store.ingest(message(id)) }
        _ = try await store.ingest(message("r1", replyTo: "mine"))
        _ = try await store.ingest(message("g1", body: "hey @me, lunch?", in: room, kind: .groupchat))
        _ = try await store.ingest(message("g2", body: "anyone?", in: room, kind: .groupchat))
        func badge(_ global: NotificationKinds) async throws -> Int {
            try await store.badgeCount(accountId: accountId, global: global, now: t0)
        }

        // Three unread in the chat, two in the room.
        let everything = try await badge(.all)
        XCTAssertEqual(everything, 5)
        // With new messages off only the reply and the mention are worth a count.
        let concerningMe = try await badge([.mentions, .replies])
        XCTAssertEqual(concerningMe, 2)
        let onlyMentions = try await badge([.mentions])
        XCTAssertEqual(onlyMentions, 1)
        let nothing = try await badge([])
        XCTAssertEqual(nothing, 0)

        // A conversation that chose its own kinds ignores Settings, one way or the other.
        let bob = try await store.conversation(accountId: accountId, jid: "bob@example.org", kind: .chat)
        try await store.setNotificationKinds(conversationId: bob.id!, [.messages])
        let chosenOn = try await badge([])
        XCTAssertEqual(chosenOn, 3)
        try await store.setNotificationKinds(conversationId: bob.id!, [])
        let chosenOff = try await badge(.all)
        XCTAssertEqual(chosenOff, 2)
    }

    func testAReactionCountsOnTheBadgeWhenReactionsAreOnUntilTheConversationIsRead() async throws {
        let accountId = account.id!
        let bob = try await store.ingest(message("mine", direction: .outgoing)).message.conversationId
        func badge(_ global: NotificationKinds, at now: Date? = nil) async throws -> Int {
            try await store.badgeCount(accountId: accountId, global: global, now: now ?? t0)
        }

        try await store.noteUnseenReaction(accountId: accountId, conversationJid: "bob@example.org")
        try await store.noteUnseenReaction(accountId: accountId, conversationJid: "bob@example.org")
        // Nothing was unread, yet there is something to see.
        let counted = try await badge(.all)
        XCTAssertEqual(counted, 2)
        let off = try await badge([.messages, .mentions, .replies])
        XCTAssertEqual(off, 0)
        try await store.setMuted(conversationId: bob, until: t0.addingTimeInterval(60))
        let muted = try await badge(.all)
        XCTAssertEqual(muted, 0)
        let expired = try await badge(.all, at: t0.addingTimeInterval(120))
        XCTAssertEqual(expired, 2)

        // Reading the conversation without anything unread in it still clears them, and sends no marker.
        let marker = try await store.acknowledgeRead(conversationId: bob)
        XCTAssertNil(marker)
        let cleared = try await badge(.all, at: t0.addingTimeInterval(120))
        XCTAssertEqual(cleared, 0)

        try await store.noteUnseenReaction(accountId: accountId, conversationJid: "bob@example.org")
        try await store.markRead(conversationId: bob)
        let readAgain = try await badge(.all, at: t0.addingTimeInterval(120))
        XCTAssertEqual(readAgain, 0)
    }

    // MARK: Reactions

    private func react(
        _ emojis: [String], to target: ReactionTarget = .stanzaId("mine"), by sender: String = "bob@example.org",
        at offset: TimeInterval = 1, in jid: String = "bob@example.org"
    ) async throws -> ReactionUpdate {
        try await store.applyIncomingReactions(
            accountId: account.id!, conversationJid: jid, target: target, senderKey: sender, emojis: emojis,
            at: t0 + offset)
    }

    func testAReactionToAMessageOfOursIsNewOnlyTheFirstTime() async throws {
        _ = try await store.ingest(message("mine", body: "lunch?", direction: .outgoing))

        let first = try await react(["👍"])
        XCTAssertEqual(first.added, ["👍"])
        XCTAssertTrue(first.changed)
        XCTAssertEqual(first.ownMessage, ReactedMessage(body: "lunch?", attachmentKind: nil))

        // The archive hands the same reaction over again on the next push.
        let again = try await react(["👍"], at: 2)
        XCTAssertEqual(again.added, [])
        XCTAssertFalse(again.changed)

        // Adding one: only that one is news.
        let more = try await react(["👍", "❤️"], at: 3)
        XCTAssertEqual(more.added, ["❤️"])
        XCTAssertTrue(more.changed)

        // Taking one back changes the set without adding anything.
        let fewer = try await react(["❤️"], at: 4)
        XCTAssertEqual(fewer.added, [])
        XCTAssertTrue(fewer.changed)
    }

    func testAReactionToAFileOfOursNamesTheKindOfFile() async throws {
        let photo = AttachmentDraft(url: "https://example.org/a.jpg", mimeType: "image/jpeg", fileName: "a.jpg")
        _ = try await store.ingest(message("mine", body: "", direction: .outgoing, attachments: [photo]))
        let update = try await react(["❤️"])
        XCTAssertEqual(update.ownMessage, ReactedMessage(body: "", attachmentKind: .image))
    }

    func testAReactionToAMessageOfSomeoneElseIsNotAboutOurs() async throws {
        _ = try await store.ingest(message("theirs", body: "mine, not yours"))
        let update = try await react(["👍"], to: .stanzaId("theirs"))
        XCTAssertEqual(update.added, ["👍"])
        XCTAssertNil(update.ownMessage)
    }

    func testReactionsInARoomFindOurMessageByTheServerId() async throws {
        _ = try await store.ingest(
            message("room-mine", serverId: "S-room", body: "hello all", direction: .outgoing, in: room, kind: .groupchat))
        let update = try await react(["😂"], to: .serverId("S-room"), by: "occupant:abc", in: room)
        XCTAssertEqual(update.added, ["😂"])
        XCTAssertEqual(update.ownMessage?.body, "hello all")
    }

    func testStaleAndUnknownReactionsChangeNothing() async throws {
        _ = try await store.ingest(message("mine", direction: .outgoing))
        _ = try await react(["👍"], at: 10)

        let stale = try await react(["😂"], at: 5)
        XCTAssertEqual(stale.result, .stale)
        XCTAssertEqual(stale.added, [])
        XCTAssertFalse(stale.changed)

        let unknownMessage = try await react(["👍"], to: .stanzaId("nothing"))
        XCTAssertEqual(unknownMessage.result, .unknownTarget)
        XCTAssertFalse(unknownMessage.changed)
        let unknownChat = try await react(["👍"], in: "carol@example.org")
        XCTAssertEqual(unknownChat.result, .unknownTarget)
        XCTAssertNil(unknownChat.ownMessage)
    }

    func testReplayingAReactionThatWasRetractedChangesNothing() async throws {
        let mine = try await store.ingest(message("mine", direction: .outgoing)).message

        let added = try await react(["👍"], at: 1)
        XCTAssertEqual(added.added, ["👍"])
        let removed = try await react([], at: 2)
        XCTAssertTrue(removed.changed)

        // The archive is read again on every push and hands the older reaction back.
        let replay = try await react(["👍"], at: 1)
        XCTAssertEqual(replay.result, .stale)
        XCTAssertEqual(replay.added, [])
        XCTAssertFalse(replay.changed)

        let again = try await react([], at: 2)
        XCTAssertFalse(again.changed)

        // The retraction marker is not shown as a reaction.
        let summaries = try await store.reactionSummaries(messageIds: [mine.id!], myKey: "me@example.org")
        XCTAssertEqual(summaries[mine.id!] ?? [], [])

        // A newer reaction after the retraction is a real one.
        let later = try await react(["🎉"], at: 3)
        XCTAssertEqual(later.added, ["🎉"])
    }
}
