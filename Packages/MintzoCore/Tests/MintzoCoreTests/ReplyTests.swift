import XCTest
@testable import MintzoCore

final class ReplyTests: XCTestCase {
    private let me = JID("me@example.org/phone")!
    private let bob = JID("bob@example.org/laptop")!
    private let room = JID("team@rooms.example.org")!
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: Compatibility quote

    func testTheQuoteNamesTheAuthorAndQuotesEveryLine() {
        XCTAssertEqual(
            ReplyFallback.quote(author: "Anna", text: "We should\nbake a cake"),
            "> Anna wrote:\n> We should\n> bake a cake\n")
    }

    func testALongMessageIsCutShortInTheQuote() {
        let quote = ReplyFallback.quote(author: "Anna", text: "1\n2\n3\n4\n5\n6")
        XCTAssertEqual(quote, "> Anna wrote:\n> 1\n> 2\n> 3\n> 4…\n")
        let wide = ReplyFallback.quote(author: "Anna", text: String(repeating: "x", count: 1000))
        XCTAssertEqual(wide, "> Anna wrote:\n> \(String(repeating: "x", count: 300))…\n")
    }

    func testTheQuoteIsCountedInCodePoints() {
        let quote = ReplyFallback.quote(author: "Zoë", text: "👍🏽 ok")
        XCTAssertEqual(ReplyFallback.length(of: quote), quote.unicodeScalars.count)
        XCTAssertGreaterThan(quote.unicodeScalars.count, quote.count)
        let split = ReplyFallback.split(body: quote + "Agreed", start: 0, end: ReplyFallback.length(of: quote))
        XCTAssertEqual(split?.quote, quote)
        XCTAssertEqual(split?.text, "Agreed")
    }

    func testOnlyAQuoteAtTheStartIsTakenOut() {
        let body = "> Anna wrote:\n> cake\nGreat idea!"
        XCTAssertEqual(ReplyFallback.split(body: body, start: 0, end: 21)?.text, "Great idea!")
        XCTAssertNil(ReplyFallback.split(body: body, start: 3, end: 21), "not at the start")
        XCTAssertNil(ReplyFallback.split(body: body, start: 0, end: 99), "past the end")
        XCTAssertNil(ReplyFallback.split(body: "Great idea!", start: 0, end: 5), "not a quote: nothing may be hidden")
    }

    func testAQuoteIsReadBackIntoAuthorAndText() {
        let parsed = ReplyFallback.parse(quote: "> Anna wrote:\n> We should\n> bake a cake\n")
        XCTAssertEqual(parsed.author, "Anna")
        XCTAssertEqual(parsed.text, "We should\nbake a cake")
        let bare = ReplyFallback.parse(quote: "> just text\n")
        XCTAssertNil(bare.author)
        XCTAssertEqual(bare.text, "just text")
    }

    func testAQuoteInAOneToOneChatNamesThePeopleInsteadOfTheirAddresses() {
        func name(_ author: String) -> String {
            ReplyFallback.displayAuthor(
                author, peerJid: "Anna@example.org", peerName: "Anna B.", myJid: "me@example.org", myName: "You")
        }
        XCTAssertEqual(name("anna@example.org"), "Anna B.")
        XCTAssertEqual(name("anna@example.org/phone"), "Anna B.", "a resource does not matter")
        XCTAssertEqual(name("me@example.org/laptop"), "You")
        XCTAssertEqual(name("Anna"), "Anna", "a name already is one")
        XCTAssertEqual(name("room@muc.example.org/anna@example.org"), "room@muc.example.org/anna@example.org")
        XCTAssertEqual(name("bob@example.org"), "bob@example.org", "somebody else keeps the address")
    }

    // MARK: Interpreting

    private func reply(_ id: String, quote: String? = nil) -> InboundReply {
        InboundReply(
            id: id, fallbackStart: quote.map { _ in 0 }, fallbackEnd: quote.map(ReplyFallback.length(of:)))
    }

    private func incoming(_ events: [InboundEvent]) throws -> IncomingMessage {
        let messages = events.compactMap { event -> IncomingMessage? in
            if case .message(let message, _) = event { return message }
            return nil
        }
        return try XCTUnwrap(messages.first)
    }

    func testAReplyKeepsItsTargetAndTheQuoteComesOutOfTheText() throws {
        let quote = "> Me wrote:\n> cake?\n"
        let stanza = InboundMessage(
            id: "m2", type: "chat", from: bob, to: me, body: quote + "Great idea!", reply: reply("m1", quote: quote))
        let message = try incoming(MessageInterpreter(accountId: 1, me: me).interpret(stanza, origin: .live, now: now))
        XCTAssertEqual(message.body, "Great idea!")
        XCTAssertEqual(message.replyToStanzaId, "m1")
        XCTAssertEqual(message.replyQuote, quote)
    }

    func testAReplyWithoutAQuoteKeepsItsText() throws {
        let stanza = InboundMessage(id: "m2", type: "chat", from: bob, to: me, body: "Great idea!", reply: reply("m1"))
        let message = try incoming(MessageInterpreter(accountId: 1, me: me).interpret(stanza, origin: .live, now: now))
        XCTAssertEqual(message.body, "Great idea!")
        XCTAssertEqual(message.replyToStanzaId, "m1")
        XCTAssertNil(message.replyQuote)
    }

    func testAnEncryptedReplyIsOnlyUnwrappedWhenItLooksLikeAQuote() throws {
        let stanza = InboundMessage(
            id: "m2", type: "chat", from: bob, to: me, body: "Secret plan", isDecrypted: true,
            reply: InboundReply(id: "m1", fallbackStart: 0, fallbackEnd: 6))
        let message = try incoming(MessageInterpreter(accountId: 1, me: me).interpret(stanza, origin: .live, now: now))
        XCTAssertEqual(message.body, "Secret plan", "a range that does not cover a quote cannot hide the text")
    }

    func testAReplyInARoomNamesTheRoomsId() throws {
        let quote = "> Bob wrote:\n> cake?\n"
        let stanza = InboundMessage(
            id: "m2", type: "groupchat", from: room.with(resource: "bob"), to: me, body: quote + "yes",
            stanzaIds: ["team@rooms.example.org": "S9"], reply: reply("S1", quote: quote))
        let message = try incoming(
            MessageInterpreter(accountId: 1, me: me).interpret(
                stanza, origin: .live, now: now, roomNicknames: ["team@rooms.example.org": "me"]))
        XCTAssertEqual(message.body, "yes")
        XCTAssertEqual(message.replyToStanzaId, "S1")
    }

    // MARK: Showing

    private var store: ChatStore!
    private var account: Account!

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    private func ingest(
        _ stanzaId: String, body: String, serverId: String? = nil, replyTo: String? = nil, quote: String? = nil,
        conversation: String = "bob@example.org", kind: ConversationKind = .chat, nick: String? = nil,
        direction: MessageDirection = .incoming, at offset: TimeInterval = 0
    ) async throws -> Message {
        try await store.ingest(IncomingMessage(
            accountId: account.id!, conversationJid: conversation, kind: kind, stanzaId: stanzaId, serverId: serverId,
            senderJid: direction == .outgoing ? "me@example.org" : conversation, senderNick: nick, direction: direction,
            body: body, sentAt: now + offset, replyToStanzaId: replyTo, replyQuote: quote)).message
    }

    private func rows(_ conversation: Message) async throws -> [MessageRow] {
        try await store.messageRows(conversationId: conversation.conversationId, myKey: "me@example.org")
    }

    func testAReplyShowsTheMessageItAnswers() async throws {
        let original = try await ingest("m1", body: "cake?")
        let answer = try await ingest("m2", body: "yes", replyTo: "m1", direction: .outgoing, at: 1)
        let all = try await rows(answer)
        XCTAssertNil(all[0].replyTo)
        let context = try XCTUnwrap(all[1].replyTo)
        XCTAssertEqual(context.targetMessageId, original.id)
        XCTAssertEqual(context.text, "cake?")
        XCTAssertFalse(context.isFromMe)
    }

    func testAReplyInARoomFindsTheMessageByTheRoomsId() async throws {
        let room = "team@rooms.example.org"
        let original = try await ingest(
            "x1", body: "cake?", serverId: "S1", conversation: room, kind: .groupchat, nick: "bob")
        // Somebody chose the id of the first message as their own to be taken for it.
        _ = try await ingest("S1", body: "forged", serverId: "S2", conversation: room, kind: .groupchat, nick: "eve", at: 1)
        let answer = try await ingest(
            "m2", body: "yes", replyTo: "S1", conversation: room, kind: .groupchat, nick: "ann", at: 2)
        let all = try await rows(answer)
        let context = try XCTUnwrap(all.last?.replyTo)
        XCTAssertEqual(context.targetMessageId, original.id)
        XCTAssertEqual(context.author, "bob")
    }

    func testTheReplyPreviewOfAHugeMessageIsCutShort() async throws {
        _ = try await ingest("m1", body: String(repeating: "cake ", count: 20_000))
        let answer = try await ingest("m2", body: "yes", replyTo: "m1", direction: .outgoing, at: 1)
        let all = try await rows(answer)
        let text = try XCTUnwrap(all[1].replyTo?.text)
        XCTAssertEqual(text.count, ReplyContext.maxTextLength)
        XCTAssertTrue(text.hasPrefix("cake cake "))
    }

    func testAReplyToAMessageThatQuotedShowsOnlyItsOwnWords() async throws {
        let original = try await ingest("m1", body: "> Ann wrote:\n> cake?\n\nyes, at five")
        let answer = try await ingest("m2", body: "great", replyTo: "m1", direction: .outgoing, at: 1)
        let all = try await rows(answer)
        XCTAssertEqual(all[1].replyTo?.text, "yes, at five")
        XCTAssertEqual(all[0].quotableText, "yes, at five")
        XCTAssertEqual(all[0].message.id, original.id)
    }

    func testAReplyToAMessageNotInTheHistoryShowsTheQuote() async throws {
        let answer = try await ingest(
            "m2", body: "yes", replyTo: "gone", quote: "> Anna wrote:\n> cake?\n", direction: .outgoing)
        let all = try await rows(answer)
        let context = try XCTUnwrap(all.first?.replyTo)
        XCTAssertNil(context.targetMessageId)
        XCTAssertEqual(context.author, "Anna")
        XCTAssertEqual(context.text, "cake?")
    }

    func testAReplyToAMessageTakenBackShowsNoText() async throws {
        let original = try await ingest("m1", body: "oops")
        try await store.database.writer.write { db in
            try db.execute(sql: "UPDATE message SET isRetracted = 1 WHERE id = ?", arguments: [original.id])
        }
        let answer = try await ingest("m2", body: "what?", replyTo: "m1", direction: .outgoing, at: 1)
        let all = try await rows(answer)
        let context = try XCTUnwrap(all.last?.replyTo)
        XCTAssertTrue(context.isRetracted)
        XCTAssertEqual(context.text, "")
    }

    func testAnOutgoingReplyKeepsWhatIsNeededToSendIt() async throws {
        let queued = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, myJid: "me@example.org",
            stanzaId: "m3", body: "yes", replyToStanzaId: "m1", replyToJid: "bob@example.org",
            replyQuote: "> bob wrote:\n> cake?\n", now: now)
        let items = try await store.pendingOutgoingItems(accountId: account.id!)
        let item = items.first { $0.message.id == queued.id }
        XCTAssertEqual(item?.message.replyToStanzaId, "m1")
        XCTAssertEqual(item?.message.replyToJid, "bob@example.org")
        XCTAssertEqual(item?.message.replyQuote, "> bob wrote:\n> cake?\n")
    }

    func testWhatCanBeAnswered() async throws {
        let plain = try await ingest("m1", body: "cake?", serverId: "S1")
        let first = try await rows(plain)
        XCTAssertEqual(first[0].replyId(inGroup: false), "m1")
        XCTAssertEqual(first[0].replyId(inGroup: true), "S1", "a room names a message by its own id")

        let unarchived = try await ingest("m2", body: "hi", at: 1)
        let second = try await rows(unarchived)
        XCTAssertNil(second[1].replyId(inGroup: true))

        let waiting = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, myJid: "me@example.org",
            stanzaId: "m3", body: "mine", now: now + 2)
        let third = try await rows(waiting)
        XCTAssertNil(third[2].replyId(inGroup: false), "the other side does not have it yet")
    }
}
