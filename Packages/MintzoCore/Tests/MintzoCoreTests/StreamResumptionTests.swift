import XCTest

@testable import MintzoCore

final class StreamResumptionTests: XCTestCase {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("stream-\(UUID().uuidString).json")
    }

    private func child(_ name: String, _ xmlns: String? = nil) -> PushHints.Child {
        PushHints.Child(name: name, xmlns: xmlns)
    }

    func testTheRecordSurvivesTheFileAndOnlyASuspendedSessionWithAnIdentifierCanBeResumed() throws {
        let store = StreamResumptionStore(url: temporaryURL())
        defer { store.clear() }
        XCTAssertNil(store.load())

        let record = StreamResumptionRecord(
            phase: .suspended, id: "abc", boundJid: "me@example.org/Mintzo-1", h: 41, maxSeconds: 600,
            updatedAt: Date(timeIntervalSince1970: 1_000))
        store.save(record)
        XCTAssertEqual(store.load(), record)
        XCTAssertTrue(record.isResumable)

        let address = "me@example.org/Mintzo-1"
        XCTAssertFalse(StreamResumptionRecord(phase: .live, id: "abc", boundJid: address, h: 1).isResumable)
        XCTAssertFalse(StreamResumptionRecord(phase: .suspended, id: nil, boundJid: address, h: 1).isResumable)
        XCTAssertFalse(StreamResumptionRecord(phase: .suspended, id: "", boundJid: address, h: 1).isResumable)
        XCTAssertFalse(StreamResumptionRecord(phase: .suspended, id: "abc", boundJid: nil, h: 1).isResumable)
    }

    func testARecordWrittenBeforeTheExtensionTookPartStillReads() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"{"phase":"suspended","id":"abc","boundJid":"me@example.org/Mintzo-1","h":7,"maxSeconds":600,"updatedAt":1000}"#
        try Data(old.utf8).write(to: url)

        let record = try XCTUnwrap(StreamResumptionStore(url: url).load())
        XCTAssertEqual(record.h, 7)
        XCTAssertEqual(record.generation, 0)
        XCTAssertFalse(record.staleForApp)
        XCTAssertTrue(record.isResumable)
    }

    func testWhatTheExtensionLeavesSurvivesTheFileAndCanBeResumedAfterIt() {
        let store = StreamResumptionStore(url: temporaryURL())
        defer { store.clear() }
        let held = StreamResumptionRecord(
            phase: .extensionHeld, id: "abc", boundJid: "me@example.org/Mintzo-1", h: 12, maxSeconds: 600,
            updatedAt: Date(timeIntervalSince1970: 1_000), generation: 3, staleForApp: true)
        store.save(held)
        XCTAssertEqual(store.load(), held)
        XCTAssertTrue(held.isResumable)
        XCTAssertFalse(StreamResumptionRecord(phase: .live, id: "abc", boundJid: "me@example.org/x", h: 1, generation: 3).isResumable)
    }

    func testAnUnreadableFileIsNoRecord() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not json".utf8).write(to: url)
        XCTAssertNil(StreamResumptionStore(url: url).load())
    }

    func testARecordIsOnlyClearedWhileItIsTheOneThatWasRead() {
        let store = StreamResumptionStore(url: temporaryURL())
        defer { store.clear() }
        let read = StreamResumptionRecord(phase: .suspended, id: "abc", h: 3, updatedAt: Date(timeIntervalSince1970: 5))
        store.save(read)

        let newer = StreamResumptionRecord(phase: .live, id: nil, h: 0, updatedAt: Date(timeIntervalSince1970: 9))
        store.save(newer)
        store.clear(ifMatching: read)
        XCTAssertEqual(store.load(), newer)

        store.clear(ifMatching: newer)
        XCTAssertNil(store.load())
    }

    func testOnlyAMessageWithContentMakesAHint() {
        var hints = PushHints()
        hints.record(
            type: "chat", from: "Typing@Example.org/phone", children: [child("composing", "http://jabber.org/protocol/chatstates")])
        hints.record(type: "chat", from: "receipt@example.org/x", children: [child("received", "urn:xmpp:receipts")])
        hints.record(
            type: "chat", from: "marker@example.org/x",
            children: [child("displayed", "urn:xmpp:chat-markers:0"), child("store", "urn:xmpp:hints")])
        hints.record(type: "error", from: "failed@example.org", children: [child("body")])
        hints.record(type: "headline", from: "news@example.org", children: [child("body")])
        hints.record(type: "chat", from: nil, children: [child("body")])
        XCTAssertTrue(hints.isEmpty)

        hints.record(type: "chat", from: "Anna@Example.org/phone", children: [child("body"), child("active", "http://jabber.org/protocol/chatstates")])
        hints.record(type: "chat", from: "bob@example.org/x", children: [child("encrypted", "eu.siacs.conversations.axolotl")])
        hints.record(type: "chat", from: "carol@example.org/x", children: [child("reactions", "urn:xmpp:reactions:0")])
        XCTAssertEqual(hints.chats, ["anna@example.org", "bob@example.org", "carol@example.org"])
        XCTAssertTrue(hints.rooms.isEmpty)
    }

    func testGroupMessagesAreHintsForTheRoomAndNotForTheSender() {
        var hints = PushHints()
        hints.record(type: "groupchat", from: "Team@muc.example.org/Anna", children: [child("body")])
        XCTAssertEqual(hints.rooms, ["team@muc.example.org"])
        XCTAssertTrue(hints.chats.isEmpty)
    }

    func testTheRoomPlanReadsHintedRoomsAndSetsMutedOnesApart() {
        var hints = PushHints()
        hints.record(type: "groupchat", from: "a@muc.example.org/x", children: [child("body")])
        hints.record(type: "groupchat", from: "b@muc.example.org/x", children: [child("body")])

        let rooms = [
            PushRoom(jid: "a@muc.example.org", nickname: "me"),
            PushRoom(jid: "b@muc.example.org", nickname: "me", isMuted: true),
            PushRoom(jid: "c@muc.example.org", nickname: "me"),
        ]
        let plan = hints.plan(for: rooms)
        XCTAssertEqual(plan.read.map(\.jid), ["a@muc.example.org"])
        XCTAssertEqual(plan.muted.map(\.jid), ["b@muc.example.org"])
    }
}
