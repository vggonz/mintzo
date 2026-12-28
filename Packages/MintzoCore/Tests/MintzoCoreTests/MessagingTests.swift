import XCTest
@testable import MintzoCore

final class MessageInterpreterTests: XCTestCase {
    private let me = JID("me@example.org/phone")!
    private let bob = JID("bob@example.org/laptop")!
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private var interpreter: MessageInterpreter!

    override func setUp() {
        interpreter = MessageInterpreter(accountId: 1, me: me)
    }

    private func message(
        id: String? = "m1", from: JID?, to: JID?, body: String? = "hi", type: String? = "chat"
    ) -> InboundMessage {
        InboundMessage(id: id, type: type, from: from, to: to, body: body)
    }

    private func incomingMessage(_ events: [InboundEvent]) -> (IncomingMessage, Acknowledgement?)? {
        for case .message(let message, let ack) in events { return (message, ack) }
        return nil
    }

    func testLiveIncomingMessage() throws {
        var stanza = message(from: bob, to: me)
        stanza.stanzaIds = ["me@example.org": "S1", "other@example.org": "X"]
        stanza.receiptRequested = true
        stanza.isMarkable = true
        let (incoming, ack) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertEqual(incoming.conversationJid, "bob@example.org")
        XCTAssertEqual(incoming.senderJid, "bob@example.org")
        XCTAssertEqual(incoming.direction, .incoming)
        XCTAssertEqual(incoming.serverId, "S1", "only the stanza-id assigned by our own server is trusted")
        XCTAssertEqual(incoming.sentAt, now)
        XCTAssertTrue(incoming.countsAsUnread)
        XCTAssertTrue(incoming.isMarkable)
        XCTAssertEqual(ack, Acknowledgement(kind: .deliveryReceipt, peer: "bob@example.org", stanzaId: "m1"))
    }

    func testMarkerAcknowledgementIsUsedWhenNoReceiptWasRequested() throws {
        var stanza = message(from: bob, to: me)
        stanza.isMarkable = true
        let (_, ack) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertEqual(ack?.kind, .chatMarker)
    }

    func testNoAcknowledgementWithoutId() throws {
        var stanza = message(id: nil, from: bob, to: me)
        stanza.receiptRequested = true
        let (incoming, ack) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertNil(ack)
        XCTAssertFalse(incoming.stanzaId.isEmpty)
    }

    func testDelayedMessageKeepsItsOriginalTime() throws {
        var stanza = message(from: bob, to: me)
        stanza.delay = now.addingTimeInterval(-3600)
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertEqual(incoming.sentAt, now.addingTimeInterval(-3600))
    }

    func testCarbonSentIsOutgoingToThePeer() throws {
        var stanza = message(from: me, to: bob)
        stanza.receiptRequested = true
        let (incoming, ack) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .carbonSent, now: now)))
        XCTAssertEqual(incoming.direction, .outgoing)
        XCTAssertEqual(incoming.conversationJid, "bob@example.org")
        XCTAssertEqual(incoming.senderJid, "me@example.org")
        XCTAssertFalse(incoming.countsAsUnread)
        XCTAssertNil(ack)
    }

    func testCarbonReceivedIsNotAcknowledged() throws {
        var stanza = message(from: bob, to: me)
        stanza.receiptRequested = true
        let (incoming, ack) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .carbonReceived, now: now)))
        XCTAssertEqual(incoming.direction, .incoming)
        XCTAssertTrue(incoming.countsAsUnread)
        XCTAssertNil(ack, "the device that really received it answers")
    }

    func testInconsistentCarbonsAreDropped() {
        // A "sent" carbon that was not sent by us, and a "received" one that claims to come from us.
        XCTAssertTrue(interpreter.interpret(message(from: bob, to: me), origin: .carbonSent, now: now).isEmpty)
        XCTAssertTrue(interpreter.interpret(message(from: me, to: bob), origin: .carbonReceived, now: now).isEmpty)
    }

    func testANoteToOurselvesIsOutgoingAndNeverAcknowledged() throws {
        let other = JID("me@example.org/tablet")!
        var stanza = message(from: other, to: JID("me@example.org")!)
        stanza.receiptRequested = true
        stanza.isMarkable = true
        for origin in [MessageOrigin.live, .carbonReceived, .carbonSent] {
            let events = interpreter.interpret(stanza, origin: origin, now: now)
            let (incoming, ack) = try XCTUnwrap(incomingMessage(events), "\(origin)")
            XCTAssertEqual(incoming.conversationJid, "me@example.org")
            XCTAssertEqual(incoming.direction, .outgoing)
            XCTAssertFalse(incoming.countsAsUnread)
            XCTAssertNil(ack)
            XCTAssertFalse(events.contains { if case .chatState = $0 { true } else { false } })
        }
    }

    func testANoteWhoseServerStrippedTheRecipientBelongsToOurOwnChat() throws {
        // Prosody removes `to` from a message sent to the sender's own bare address, in live copies and in the archive.
        let tablet = JID("me@example.org/tablet")!
        let archived = MessageOrigin.archive(id: "A9", timestamp: now, isCatchUp: true)
        for origin in [MessageOrigin.live, .carbonReceived, archived] {
            var stanza = message(from: tablet, to: nil)
            stanza.receiptRequested = true
            let events = interpreter.interpret(stanza, origin: origin, now: now)
            let (incoming, ack) = try XCTUnwrap(incomingMessage(events), "\(origin)")
            XCTAssertEqual(incoming.conversationJid, "me@example.org")
            XCTAssertEqual(incoming.direction, .outgoing)
            XCTAssertFalse(incoming.countsAsUnread)
            XCTAssertNil(ack)
        }
        // A "sent" carbon always names the recipient; one without it is not a note.
        XCTAssertTrue(interpreter.interpret(message(from: tablet, to: nil), origin: .carbonSent, now: now).isEmpty)
    }

    func testANoteAddressedToOneOfOurOwnResourcesIsInOurOwnChat() throws {
        let to = JID("me@example.org/notes")!
        for origin in [MessageOrigin.live, .carbonReceived, .carbonSent] {
            let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(
                message(from: me, to: to), origin: origin, now: now)), "\(origin)")
            XCTAssertEqual(incoming.conversationJid, "me@example.org")
            XCTAssertEqual(incoming.direction, .outgoing)
        }
    }

    func testArchiveMessageUsesArchiveIdAndTimestamp() throws {
        let stamp = now.addingTimeInterval(-86_400)
        let origin = MessageOrigin.archive(id: "A7", timestamp: stamp, isCatchUp: false)
        var stanza = message(from: bob, to: nil)
        stanza.stanzaIds = ["me@example.org": "ignored"]
        let (incoming, ack) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: origin, now: now)))
        XCTAssertEqual(incoming.serverId, "A7")
        XCTAssertEqual(incoming.sentAt, stamp)
        XCTAssertEqual(incoming.direction, .incoming, "an archived message without a recipient was sent to us")
        XCTAssertFalse(incoming.countsAsUnread)
        XCTAssertNil(ack)
    }

    func testCatchUpMessagesAreNewAndAcknowledged() throws {
        let origin = MessageOrigin.archive(id: "A8", timestamp: now, isCatchUp: true)
        var stanza = message(from: bob, to: me)
        stanza.receiptRequested = true
        let (incoming, ack) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: origin, now: now)))
        XCTAssertTrue(incoming.countsAsUnread)
        XCTAssertNotNil(ack)
    }

    func testArchivedOwnMessageIsOutgoing() throws {
        let origin = MessageOrigin.archive(id: "A9", timestamp: now, isCatchUp: true)
        let (incoming, ack) = try XCTUnwrap(
            incomingMessage(interpreter.interpret(message(from: me, to: bob), origin: origin, now: now)))
        XCTAssertEqual(incoming.direction, .outgoing)
        XCTAssertEqual(incoming.conversationJid, "bob@example.org")
        XCTAssertFalse(incoming.countsAsUnread)
        XCTAssertNil(ack)
    }

    func testReceiptAndMarkersUpdateOurMessages() {
        var receipt = message(id: "r1", from: bob, to: me, body: nil)
        receipt.receiptReceivedId = "out1"
        XCTAssertEqual(
            interpreter.interpret(receipt, origin: .live, now: now),
            [.delivered(conversationJid: "bob@example.org", stanzaId: "out1")])

        var displayed = message(id: "r2", from: bob, to: me, body: nil)
        displayed.marker = .displayed
        displayed.markerId = "out2"
        XCTAssertEqual(
            interpreter.interpret(displayed, origin: .live, now: now),
            [.displayed(conversationJid: "bob@example.org", stanzaId: "out2")])

        var received = message(id: "r3", from: bob, to: me, body: nil)
        received.marker = .received
        received.markerId = "out3"
        XCTAssertEqual(
            interpreter.interpret(received, origin: .live, now: now),
            [.delivered(conversationJid: "bob@example.org", stanzaId: "out3")])
    }

    func testOwnReceiptsFromAnotherDeviceDoNotChangeStatus() {
        var receipt = message(id: "r1", from: me, to: bob, body: nil)
        receipt.receiptReceivedId = "in1"
        XCTAssertTrue(interpreter.interpret(receipt, origin: .carbonSent, now: now).isEmpty)
    }

    func testChatStates() {
        var composing = message(id: nil, from: bob, to: me, body: nil)
        composing.chatState = .composing
        XCTAssertEqual(
            interpreter.interpret(composing, origin: .live, now: now),
            [.chatState(peer: "bob@example.org", state: .composing)])
        XCTAssertTrue(interpreter.interpret(composing, origin: .carbonReceived, now: now).isEmpty)

        // A message with text implies the sender stopped typing.
        let events = interpreter.interpret(message(from: bob, to: me), origin: .live, now: now)
        XCTAssertEqual(events.last, .chatState(peer: "bob@example.org", state: .active))
    }

    func testErrorBounceFailsTheMessage() {
        let bounce = message(id: "out9", from: bob, to: me, body: nil, type: "error")
        XCTAssertEqual(
            interpreter.interpret(bounce, origin: .live, now: now),
            [.failed(conversationJid: "bob@example.org", stanzaId: "out9")])
        XCTAssertTrue(interpreter.interpret(bounce, origin: .carbonReceived, now: now).isEmpty)
    }

    func testHeadlineAndGroupRelatedTrafficIsIgnored() {
        XCTAssertTrue(interpreter.interpret(message(from: bob, to: me, type: "headline"), origin: .live, now: now).isEmpty)
        var mediated = message(from: bob, to: me)
        mediated.isGroupRelated = true
        XCTAssertTrue(interpreter.interpret(mediated, origin: .live, now: now).isEmpty)
    }

    private let room = JID("team@rooms.example.org")!
    private func groupMessage(_ nick: String?, body: String? = "hello all", id: String? = "g1") -> InboundMessage {
        InboundMessage(
            id: id, type: "groupchat", from: nick.flatMap { room.with(resource: $0) } ?? room, to: me, body: body)
    }

    func testGroupMessageFromAnotherOccupant() throws {
        var stanza = groupMessage("alice")
        stanza.stanzaIds = [room.bareString: "S1"]
        let events = interpreter.interpret(stanza, origin: .live, now: now, roomNicknames: [room.bareString: "me"])
        let (incoming, ack) = try XCTUnwrap(incomingMessage(events))
        XCTAssertEqual(incoming.kind, .groupchat)
        XCTAssertEqual(incoming.conversationJid, "team@rooms.example.org")
        XCTAssertEqual(incoming.senderJid, "team@rooms.example.org/alice")
        XCTAssertEqual(incoming.senderNick, "alice")
        XCTAssertEqual(incoming.direction, .incoming)
        XCTAssertEqual(incoming.serverId, "S1")
        XCTAssertTrue(incoming.countsAsUnread)
        XCTAssertNil(ack, "groups get no receipts or markers")
    }

    func testReflectedOwnGroupMessageIsOutgoingAndKeepsOurStanzaId() throws {
        var stanza = groupMessage("me", id: "server-rewritten")
        stanza.originId = "mine-1"
        let events = interpreter.interpret(stanza, origin: .live, now: now, roomNicknames: [room.bareString: "me"])
        let (incoming, _) = try XCTUnwrap(incomingMessage(events))
        XCTAssertEqual(incoming.direction, .outgoing)
        XCTAssertEqual(incoming.senderJid, "me@example.org")
        XCTAssertEqual(incoming.stanzaId, "mine-1")
        XCTAssertFalse(incoming.countsAsUnread)
    }

    func testOwnNicknameIsOnlyKnownPerRoom() throws {
        let events = interpreter.interpret(
            groupMessage("me"), origin: .live, now: now, roomNicknames: ["other@rooms.example.org": "me"])
        XCTAssertEqual(try XCTUnwrap(incomingMessage(events)).0.direction, .incoming)
    }

    func testGroupArchiveMessageUsesArchiveIdAndIsNotUnread() throws {
        let stamp = now.addingTimeInterval(-7200)
        let origin = MessageOrigin.archive(id: "R5", timestamp: stamp, isCatchUp: false)
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(groupMessage("alice"), origin: origin, now: now)))
        XCTAssertEqual(incoming.serverId, "R5")
        XCTAssertEqual(incoming.sentAt, stamp)
        XCTAssertFalse(incoming.countsAsUnread)
    }

    func testGroupMessageWithoutNicknameIsNotAPerson() {
        XCTAssertTrue(interpreter.interpret(groupMessage(nil), origin: .live, now: now).isEmpty)
    }

    func testRoomSubjectIsAnEventNotAMessage() {
        var stanza = groupMessage("alice", body: nil)
        stanza.subject = "Release planning"
        XCTAssertEqual(
            interpreter.interpret(stanza, origin: .live, now: now),
            [.roomSubject(roomJid: "team@rooms.example.org", subject: "Release planning")])
        stanza.subject = ""
        XCTAssertEqual(
            interpreter.interpret(stanza, origin: .live, now: now),
            [.roomSubject(roomJid: "team@rooms.example.org", subject: nil)])
        stanza.subject = "Old"
        XCTAssertTrue(interpreter.interpret(stanza, origin: .archive(id: "x", timestamp: nil, isCatchUp: false), now: now).isEmpty)
    }

    func testEncryptedGroupMessageIsUnreadableForNow() throws {
        var stanza = groupMessage("alice", body: "I sent you an OMEMO encrypted message")
        stanza.encryption = "eu.siacs.conversations.axolotl"
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertTrue(incoming.decryptionFailed)
        XCTAssertEqual(incoming.body, "")
    }

    func testInvitations() {
        var direct = InboundMessage(id: "i1", type: nil, from: bob, to: me)
        direct.invitation = InboundInvitation(
            roomJid: "Team@Rooms.Example.org", inviter: "bob@example.org/laptop", reason: "join us", password: "")
        XCTAssertEqual(
            interpreter.interpret(direct, origin: .live, now: now),
            [.invitation(RoomInvitation(
                accountId: 1, roomJid: "team@rooms.example.org", inviter: "bob@example.org", reason: "join us",
                password: nil, receivedAt: now))])
        XCTAssertTrue(interpreter.interpret(direct, origin: .archive(id: "a", timestamp: nil, isCatchUp: true), now: now).isEmpty)

        var ours = direct
        ours.invitation?.inviter = "me@example.org/phone"
        XCTAssertTrue(interpreter.interpret(ours, origin: .live, now: now).isEmpty)

        var notARoom = direct
        notARoom.invitation?.roomJid = "example.org"
        XCTAssertTrue(interpreter.interpret(notARoom, origin: .live, now: now).isEmpty)
    }

    func testBlankBodyIsNotAMessage() {
        let events = interpreter.interpret(message(from: bob, to: me, body: "  \n"), origin: .live, now: now)
        XCTAssertNil(incomingMessage(events))
    }

    func testTypeNormalWithBodyIsAMessage() {
        XCTAssertNotNil(incomingMessage(interpreter.interpret(message(from: bob, to: me, type: "normal"), origin: .live, now: now)))
        XCTAssertNotNil(incomingMessage(interpreter.interpret(message(from: bob, to: me, type: nil), origin: .live, now: now)))
    }

    func testEncryptedMessageKeepsNoFallbackTextAndIsNotAcknowledged() throws {
        var stanza = message(from: bob, to: me, body: "I sent you an OMEMO encrypted message but your client doesn't seem to support that.")
        stanza.encryption = "eu.siacs.conversations.axolotl"
        stanza.receiptRequested = true
        stanza.isMarkable = true
        let (incoming, ack) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertEqual(incoming.body, "")
        XCTAssertTrue(incoming.decryptionFailed)
        XCTAssertTrue(incoming.isEncrypted)
        XCTAssertTrue(incoming.countsAsUnread)
        XCTAssertFalse(incoming.isMarkable)
        XCTAssertNil(ack)
    }

    func testEncryptedMessageWithoutFallbackBodyIsStillShown() throws {
        var stanza = message(from: bob, to: me, body: nil)
        stanza.encryption = "eu.siacs.conversations.axolotl"
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertTrue(incoming.decryptionFailed)
    }

    func testEncryptedCopyOfOurOtherDevicesMessageIsOutgoing() throws {
        var stanza = message(from: me, to: bob, body: "fallback")
        stanza.encryption = "eu.siacs.conversations.axolotl"
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .carbonSent, now: now)))
        XCTAssertEqual(incoming.direction, .outgoing)
        XCTAssertEqual(incoming.conversationJid, "bob@example.org")
        XCTAssertTrue(incoming.decryptionFailed)
    }

    func testEncryptedMessageEndsTheTypingIndication() {
        var stanza = message(from: bob, to: me, body: "fallback")
        stanza.encryption = "eu.siacs.conversations.axolotl"
        let events = interpreter.interpret(stanza, origin: .live, now: now)
        XCTAssertTrue(events.contains(.chatState(peer: "bob@example.org", state: .active)))
    }

    // MARK: Reactions

    private func reaction(_ stanza: InboundMessage, target: String = "m1", emojis: [String] = ["👍"]) -> InboundMessage {
        var stanza = stanza
        stanza.id = "r1"
        stanza.body = nil
        stanza.reactions = InboundReactions(targetId: target, emojis: emojis)
        return stanza
    }

    func testReactionFromContactIsNotAMessage() {
        let events = interpreter.interpret(reaction(message(from: bob, to: me)), origin: .live, now: now)
        XCTAssertEqual(events, [.reactions(
            conversationJid: "bob@example.org", target: .stanzaId("m1"), senderKey: "bob@example.org",
            emojis: ["👍"], at: now)])
    }

    func testReactionWithFallbackBodyIsStillOnlyAReaction() {
        var stanza = reaction(message(from: bob, to: me))
        stanza.body = "👍"
        let events = interpreter.interpret(stanza, origin: .live, now: now)
        XCTAssertNil(incomingMessage(events))
        XCTAssertEqual(events.count, 1)
    }

    func testReactionFromOurOtherDeviceCountsAsOurs() {
        let events = interpreter.interpret(
            reaction(message(from: me, to: bob), emojis: []), origin: .carbonSent, now: now)
        XCTAssertEqual(events, [.reactions(
            conversationJid: "bob@example.org", target: .stanzaId("m1"), senderKey: "me@example.org", emojis: [], at: now)])
    }

    func testForgedCarbonReactionIsIgnored() {
        XCTAssertTrue(interpreter.interpret(reaction(message(from: bob, to: bob)), origin: .carbonSent, now: now).isEmpty)
    }

    func testReactionFromArchiveUsesTheArchiveTime() {
        let archived = Date(timeIntervalSince1970: 1_600_000_000)
        let events = interpreter.interpret(
            reaction(message(from: bob, to: me)), origin: .archive(id: "A1", timestamp: archived, isCatchUp: true), now: now)
        XCTAssertEqual(events, [.reactions(
            conversationJid: "bob@example.org", target: .stanzaId("m1"), senderKey: "bob@example.org",
            emojis: ["👍"], at: archived)])
    }

    func testGroupReactionIsAddressedByRoomIdAndOccupant() {
        var stanza = reaction(groupMessage("alice"), target: "S9")
        stanza.occupantId = "occ-1"
        let events = interpreter.interpret(stanza, origin: .live, now: now, roomNicknames: [room.bareString: "me"])
        XCTAssertEqual(events, [.reactions(
            conversationJid: "team@rooms.example.org", target: .serverId("S9"), senderKey: "occupant:occ-1",
            emojis: ["👍"], at: now, senderNick: "alice")])

        let withoutOccupantId = reaction(groupMessage("alice"), target: "S9")
        XCTAssertEqual(
            interpreter.interpret(withoutOccupantId, origin: .live, now: now, roomNicknames: [room.bareString: "me"]),
            [.reactions(
                conversationJid: "team@rooms.example.org", target: .serverId("S9"),
                senderKey: "team@rooms.example.org/alice", emojis: ["👍"], at: now, senderNick: "alice")])
    }

    func testOwnGroupReactionIsNotAppliedFromTheLiveReflection() {
        let stanza = reaction(groupMessage("me"), target: "S9")
        let nicknames = [room.bareString: "me"]
        XCTAssertTrue(interpreter.interpret(stanza, origin: .live, now: now, roomNicknames: nicknames).isEmpty)
        let events = interpreter.interpret(
            stanza, origin: .archive(id: "A1", timestamp: now, isCatchUp: true), now: now, roomNicknames: nicknames)
        XCTAssertEqual(events, [.reactions(
            conversationJid: "team@rooms.example.org", target: .serverId("S9"), senderKey: "me@example.org",
            emojis: ["👍"], at: now, senderNick: "me")])
    }

    // MARK: Corrections and retractions

    func testACorrectionIsAMessageThatNamesTheOneItReplaces() throws {
        var stanza = message(id: "m2", from: bob, to: me, body: "fixed")
        stanza.replaceId = "m1"
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertEqual(incoming.replaces, "m1")
        XCTAssertEqual(incoming.stanzaId, "m2")
    }

    func testAnUnreadableCorrectionIsNotACorrection() throws {
        var stanza = message(id: "m2", from: bob, to: me, body: "fallback")
        stanza.replaceId = "m1"
        stanza.encryption = "eu.siacs.conversations.axolotl"
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertNil(incoming.replaces)
        XCTAssertTrue(incoming.decryptionFailed)
    }

    func testARetractionFromTheContactIsNotAMessage() {
        var stanza = message(id: "r1", from: bob, to: me, body: "retracted a message")
        stanza.retraction = InboundRetraction(targetId: "m1")
        XCTAssertEqual(
            interpreter.interpret(stanza, origin: .live, now: now),
            [.retraction(conversationJid: "bob@example.org", targetId: "m1", senderJid: "bob@example.org")])
    }

    func testARetractionFromOurOtherDeviceTargetsOurMessage() {
        var stanza = message(id: "r1", from: me, to: bob, body: nil)
        stanza.retraction = InboundRetraction(targetId: "m1")
        XCTAssertEqual(
            interpreter.interpret(stanza, origin: .carbonSent, now: now),
            [.retraction(conversationJid: "bob@example.org", targetId: "m1", senderJid: "me@example.org")])
    }

    func testATombstoneKeepsThePlaceOfAMessageWithoutContentOrAcknowledgement() throws {
        var stanza = message(from: bob, to: me, body: nil)
        stanza.isTombstone = true
        stanza.receiptRequested = true
        let (incoming, ack) = try XCTUnwrap(incomingMessage(interpreter.interpret(
            stanza, origin: .archive(id: "A1", timestamp: now, isCatchUp: true), now: now)))
        XCTAssertTrue(incoming.isRetracted)
        XCTAssertEqual(incoming.body, "")
        XCTAssertFalse(incoming.countsAsUnread)
        XCTAssertNil(ack)
    }

    func testTheTombstoneOfACorrectionIsIgnored() {
        var stanza = message(from: bob, to: me, body: nil)
        stanza.isTombstone = true
        stanza.replaceId = "m0"
        XCTAssertTrue(interpreter.interpret(stanza, origin: .archive(id: "A1", timestamp: now, isCatchUp: false), now: now).isEmpty)
    }

    func testAGroupRetractionNamesTheOccupantIdWhenTheRoomGivesOne() throws {
        var retraction = groupMessage("alice", body: nil, id: "r1")
        retraction.retraction = InboundRetraction(targetId: "S9")
        retraction.occupantId = "occ-A"
        XCTAssertEqual(
            interpreter.interpret(retraction, origin: .live, now: now, roomNicknames: [room.bareString: "me"]),
            [.retraction(conversationJid: "team@rooms.example.org", targetId: "S9", senderJid: "occupant:occ-A")])

        retraction.occupantId = ""
        XCTAssertEqual(
            interpreter.interpret(retraction, origin: .live, now: now, roomNicknames: [room.bareString: "me"]),
            [.retraction(conversationJid: "team@rooms.example.org", targetId: "S9", senderJid: "team@rooms.example.org/alice")],
            "an empty id says nothing")

        var message = groupMessage("alice")
        message.occupantId = "occ-A"
        let events = interpreter.interpret(message, origin: .live, now: now, roomNicknames: [room.bareString: "me"])
        XCTAssertEqual(try XCTUnwrap(incomingMessage(events)).0.occupantId, "occ-A")

        var mine = groupMessage("me")
        mine.occupantId = "occ-ME"
        let own = interpreter.interpret(mine, origin: .live, now: now, roomNicknames: [room.bareString: "me"])
        XCTAssertNil(try XCTUnwrap(incomingMessage(own)).0.occupantId, "our own messages are told by our address")
    }

    func testAGroupRetractionFromAnOccupantNamesTheRoomsId() {
        var stanza = groupMessage("alice", body: nil, id: "r1")
        stanza.retraction = InboundRetraction(targetId: "S9")
        XCTAssertEqual(
            interpreter.interpret(stanza, origin: .live, now: now, roomNicknames: [room.bareString: "me"]),
            [.retraction(conversationJid: "team@rooms.example.org", targetId: "S9", senderJid: "team@rooms.example.org/alice")])
    }

    func testOwnGroupRetractionAndCorrectionAreNotAppliedFromTheLiveReflection() {
        let nicknames = [room.bareString: "me"]
        var retraction = groupMessage("me", body: nil)
        retraction.retraction = InboundRetraction(targetId: "S9")
        XCTAssertTrue(interpreter.interpret(retraction, origin: .live, now: now, roomNicknames: nicknames).isEmpty)
        XCTAssertEqual(
            interpreter.interpret(
                retraction, origin: .archive(id: "A1", timestamp: now, isCatchUp: true), now: now, roomNicknames: nicknames),
            [.retraction(conversationJid: "team@rooms.example.org", targetId: "S9", senderJid: "me@example.org")])

        var correction = groupMessage("me", body: "fixed", id: "g2")
        correction.replaceId = "g1"
        XCTAssertTrue(interpreter.interpret(correction, origin: .live, now: now, roomNicknames: nicknames).isEmpty)
    }

    func testOnlyTheRoomItselfCanModerate() {
        var fromRoom = groupMessage(nil, body: nil)
        fromRoom.retraction = InboundRetraction(targetId: "S9", isModeration: true)
        XCTAssertEqual(
            interpreter.interpret(fromRoom, origin: .live, now: now, roomNicknames: [room.bareString: "me"]),
            [.retraction(conversationJid: "team@rooms.example.org", targetId: "S9", senderJid: nil)])

        var fromOccupant = groupMessage("alice", body: nil)
        fromOccupant.retraction = InboundRetraction(targetId: "S9", isModeration: true)
        XCTAssertEqual(
            interpreter.interpret(fromOccupant, origin: .live, now: now, roomNicknames: [room.bareString: "me"]),
            [.retraction(conversationJid: "team@rooms.example.org", targetId: "S9", senderJid: "team@rooms.example.org/alice")],
            "an occupant claiming to moderate is just retracting, which only works on its own messages")
    }

    // MARK: Files

    private let secretHex = String(repeating: "ab", count: 44)

    func testAnOutOfBandLinkMakesAnAttachmentAndEmptiesTheBody() throws {
        var stanza = message(from: bob, to: me, body: "https://up.example.org/abc/photo%201.jpg")
        stanza.oobUrl = "https://up.example.org/abc/photo%201.jpg"
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertEqual(incoming.body, "")
        XCTAssertEqual(incoming.attachments.count, 1)
        XCTAssertEqual(incoming.attachments[0].url, "https://up.example.org/abc/photo%201.jpg")
        XCTAssertEqual(incoming.attachments[0].fileName, "photo 1.jpg")
        XCTAssertEqual(incoming.attachments[0].mimeType, "image/jpeg")
        XCTAssertNil(incoming.attachments[0].encryptionSecret)
    }

    func testACaptionNextToTheLinkIsKept() throws {
        var stanza = message(from: bob, to: me, body: "look at this")
        stanza.oobUrl = "https://up.example.org/abc/doc.pdf"
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertEqual(incoming.body, "look at this")
        XCTAssertEqual(incoming.attachments.first?.mimeType, "application/pdf")
    }

    func testOnlyHTTPSLinksAreFiles() throws {
        var stanza = message(from: bob, to: me, body: "http://up.example.org/a.jpg")
        stanza.oobUrl = "http://up.example.org/a.jpg"
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertTrue(incoming.attachments.isEmpty)
        XCTAssertEqual(incoming.body, "http://up.example.org/a.jpg")
    }

    func testAnEncryptedFileLinkCarriesItsKey() throws {
        var stanza = message(from: bob, to: me, body: "aesgcm://up.example.org/abc/voice.m4a#\(secretHex)")
        stanza.isDecrypted = true
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertEqual(incoming.body, "")
        XCTAssertTrue(incoming.isEncrypted)
        let file = try XCTUnwrap(incoming.attachments.first)
        XCTAssertEqual(file.url, "https://up.example.org/abc/voice.m4a")
        XCTAssertEqual(file.encryptionSecret, Data(repeating: 0xab, count: 44))
        XCTAssertEqual(file.mimeType, "audio/mp4")
    }

    func testTheClearLinkOfAnEncryptedMessageIsNotTrusted() throws {
        var stanza = message(from: bob, to: me, body: "hello")
        stanza.isDecrypted = true
        stanza.oobUrl = "https://evil.example.net/tracker.png"
        let (incoming, _) = try XCTUnwrap(incomingMessage(interpreter.interpret(stanza, origin: .live, now: now)))
        XCTAssertTrue(incoming.attachments.isEmpty)
        XCTAssertEqual(incoming.body, "hello")
    }

    func testMalformedEncryptedLinksStayText() {
        XCTAssertNil(AttachmentLinks.aesgcmLink("aesgcm://up.example.org/a.jpg#abcd"))
        XCTAssertNil(AttachmentLinks.aesgcmLink("aesgcm://up.example.org/a.jpg"))
        XCTAssertNil(AttachmentLinks.aesgcmLink("aesgcm://up.example.org/a.jpg#" + String(repeating: "zz", count: 44)))
        XCTAssertNotNil(AttachmentLinks.aesgcmLink("aesgcm://up.example.org/a.jpg#" + String(repeating: "00", count: 48)))
    }

    func testShareLinkRoundTrips() throws {
        let secret = Data((0..<44).map { UInt8($0) })
        let link = AttachmentLinks.shareLink(url: "https://up.example.org/abc/a.png", secret: secret)
        XCTAssertTrue(link.hasPrefix("aesgcm://up.example.org/abc/a.png#000102"))
        let parsed = try XCTUnwrap(AttachmentLinks.aesgcmLink(link))
        XCTAssertEqual(parsed.url, "https://up.example.org/abc/a.png")
        XCTAssertEqual(parsed.secret, secret)
        XCTAssertEqual(AttachmentLinks.shareLink(url: "https://up.example.org/a.png", secret: nil), "https://up.example.org/a.png")
    }

    func testAGroupFileIsAnAttachmentToo() throws {
        var stanza = groupMessage("alice")
        stanza.body = "https://up.example.org/abc/clip.mp4"
        stanza.oobUrl = "https://up.example.org/abc/clip.mp4"
        let events = interpreter.interpret(stanza, origin: .live, now: now, roomNicknames: [room.bareString: "me"])
        let (incoming, _) = try XCTUnwrap(incomingMessage(events))
        XCTAssertEqual(incoming.body, "")
        XCTAssertEqual(AttachmentKind(mimeType: incoming.attachments.first?.mimeType), .video)
    }
}

final class TypingTrackerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    func testComposingThenActiveClears() {
        var tracker = TypingTracker(timeout: 30)
        XCTAssertTrue(tracker.apply(.composing, peer: "bob@example.org", at: t0))
        XCTAssertFalse(tracker.apply(.composing, peer: "bob@example.org", at: t0.addingTimeInterval(5)), "no change")
        XCTAssertEqual(tracker.typing, ["bob@example.org"])
        XCTAssertTrue(tracker.apply(.paused, peer: "bob@example.org", at: t0.addingTimeInterval(6)))
        XCTAssertTrue(tracker.typing.isEmpty)
        XCTAssertFalse(tracker.apply(.active, peer: "bob@example.org", at: t0.addingTimeInterval(7)))
    }

    func testStaleIndicationsExpire() {
        var tracker = TypingTracker(timeout: 30)
        tracker.apply(.composing, peer: "a@example.org", at: t0)
        tracker.apply(.composing, peer: "b@example.org", at: t0.addingTimeInterval(20))
        XCTAssertEqual(tracker.nextExpiry, t0.addingTimeInterval(30))
        XCTAssertFalse(tracker.expire(at: t0.addingTimeInterval(29)))
        XCTAssertTrue(tracker.expire(at: t0.addingTimeInterval(31)))
        XCTAssertEqual(tracker.typing, ["b@example.org"])
    }
}

final class ChatStoreMessagingTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    private func queue(_ stanzaId: String, to jid: String = "bob@example.org", at offset: TimeInterval = 0) async throws {
        _ = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: jid, kind: .chat, myJid: "me@example.org",
            stanzaId: stanzaId, body: "text \(stanzaId)", now: t0 + offset)
    }

    private func receive(_ stanzaId: String, markable: Bool, at offset: TimeInterval) async throws -> IngestResult {
        try await store.ingest(IncomingMessage(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, stanzaId: stanzaId,
            senderJid: "bob@example.org", direction: .incoming, body: "hi", sentAt: t0 + offset, isMarkable: markable))
    }

    private func status(_ stanzaId: String) async throws -> MessageStatus? {
        let conversation = try await store.conversation(accountId: account.id!, jid: "bob@example.org", kind: .chat)
        let rows = try await store.messageRows(conversationId: conversation.id!, myKey: "me@example.org")
        return rows.first { $0.message.stanzaId == stanzaId }?.message.status
    }

    func testPendingOutgoingItemsCarryTheConversation() async throws {
        try await queue("a", at: 0)
        try await queue("b", to: "carol@example.org", at: 1)
        let items = try await store.pendingOutgoingItems(accountId: account.id!)
        XCTAssertEqual(items.map(\.message.stanzaId), ["a", "b"])
        XCTAssertEqual(items.map(\.conversationJid), ["bob@example.org", "carol@example.org"])
        XCTAssertEqual(items.map(\.kind), [.chat, .chat])

        let conversation = try await store.conversation(accountId: account.id!, jid: "bob@example.org", kind: .chat)
        try await store.updateStatus(conversationId: conversation.id!, stanzaId: "a", to: .sent)
        let remaining = try await store.pendingOutgoingItems(accountId: account.id!)
        XCTAssertEqual(remaining.map(\.message.stanzaId), ["b"])
    }

    func testDeliveryStatusOnlyMovesForward() async throws {
        try await queue("a")
        let account = account.id!
        let ok = try await store.applyDeliveryStatus(accountId: account, conversationJid: "bob@example.org", stanzaId: "a", status: .delivered)
        XCTAssertTrue(ok)
        let back = try await store.applyDeliveryStatus(accountId: account, conversationJid: "bob@example.org", stanzaId: "a", status: .sent)
        XCTAssertFalse(back)
        let unknown = try await store.applyDeliveryStatus(accountId: account, conversationJid: "bob@example.org", stanzaId: "zzz", status: .delivered)
        XCTAssertFalse(unknown)
        let status = try await status("a")
        XCTAssertEqual(status, .delivered)
    }

    func testDisplayedCoversOlderMessagesOnly() async throws {
        try await queue("old", at: 0)
        try await queue("mid", at: 10)
        try await queue("new", at: 20)
        let conversation = try await store.conversation(accountId: account.id!, jid: "bob@example.org", kind: .chat)
        for id in ["old", "mid", "new"] {
            try await store.updateStatus(conversationId: conversation.id!, stanzaId: id, to: .sent)
        }
        try await store.applyDeliveryStatus(accountId: account.id!, conversationJid: "bob@example.org", stanzaId: "mid", status: .displayed)
        let statuses = [try await status("old"), try await status("mid"), try await status("new")]
        XCTAssertEqual(statuses, [.displayed, .displayed, .sent])
    }

    func testAcknowledgeReadReturnsTheLatestMarkableMessage() async throws {
        _ = try await receive("m1", markable: true, at: 0)
        _ = try await receive("m2", markable: true, at: 10)
        _ = try await receive("m3", markable: false, at: 20)
        let conversation = try await store.conversation(accountId: account.id!, jid: "bob@example.org", kind: .chat)

        let marker = try await store.acknowledgeRead(conversationId: conversation.id!)
        XCTAssertEqual(marker, ReadMarker(conversationJid: "bob@example.org", stanzaId: "m2"))
        let again = try await store.acknowledgeRead(conversationId: conversation.id!)
        XCTAssertNil(again, "nothing unread any more")

        let items = try await firstValue(store.conversationListStream(accountId: account.id!))
        XCTAssertEqual(items.first?.conversation.unreadCount, 0)
    }

    func testAcknowledgeReadWithoutMarkableMessagesOnlyClearsTheCounter() async throws {
        _ = try await receive("m1", markable: false, at: 0)
        let conversation = try await store.conversation(accountId: account.id!, jid: "bob@example.org", kind: .chat)
        let marker = try await store.acknowledgeRead(conversationId: conversation.id!)
        XCTAssertNil(marker)
        let items = try await firstValue(store.conversationListStream(accountId: account.id!))
        XCTAssertEqual(items.first?.conversation.unreadCount, 0)
    }

    func testUnreadableMessageIsStoredWithoutTextAndFlaggedInTheList() async throws {
        _ = try await store.ingest(IncomingMessage(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, stanzaId: "enc1",
            senderJid: "bob@example.org", direction: .incoming, body: "", sentAt: t0, isEncrypted: true,
            decryptionFailed: true))
        let items = try await firstValue(store.conversationListStream(accountId: account.id!))
        XCTAssertEqual(items.first?.lastDecryptionFailed, true)
        XCTAssertEqual(items.first?.lastBody, "")
        XCTAssertEqual(items.first?.conversation.unreadCount, 1)

        let conversation = try await store.conversation(accountId: account.id!, jid: "bob@example.org", kind: .chat)
        let rows = try await store.messageRows(conversationId: conversation.id!, myKey: "me@example.org")
        XCTAssertEqual(rows.first?.message.decryptionFailed, true)
        XCTAssertEqual(rows.first?.message.isEncrypted, true)

        _ = try await receive("m2", markable: false, at: 10)
        let later = try await firstValue(store.conversationListStream(accountId: account.id!))
        XCTAssertEqual(later.first?.lastDecryptionFailed, false)
    }

    func testArchiveAnchorRoundTrip() async throws {
        let initial = try await store.archiveAnchor(accountId: account.id!)
        XCTAssertNil(initial)
        try await store.setArchiveAnchor(accountId: account.id!, id: "A1")
        try await store.setArchiveAnchor(accountId: account.id!, id: "A2")
        let anchor = try await store.archiveAnchor(accountId: account.id!)
        XCTAssertEqual(anchor, "A2")
        try await store.clearArchiveAnchor(accountId: account.id!)
        let cleared = try await store.archiveAnchor(accountId: account.id!)
        XCTAssertNil(cleared)
    }

    func testOldestArchiveId() async throws {
        let none = try await store.oldestArchiveId(accountId: account.id!, conversationJid: "bob@example.org")
        XCTAssertNil(none)
        for (id, offset) in [("S2", 20.0), ("S1", 10.0), ("S3", 30.0)] {
            _ = try await store.ingest(IncomingMessage(
                accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, stanzaId: "m\(id)", serverId: id,
                senderJid: "bob@example.org", direction: .incoming, body: "x", sentAt: t0 + offset))
        }
        let oldest = try await store.oldestArchiveId(accountId: account.id!, conversationJid: "bob@example.org")
        XCTAssertEqual(oldest, "S1")
    }

    private func firstValue<T: Sendable>(_ stream: AsyncThrowingStream<T, Error>) async throws -> T {
        for try await value in stream { return value }
        XCTFail("the stream ended without a value")
        throw CancellationError()
    }
}
