import GRDB
import XCTest
@testable import MintzoCore

final class CallOutcomeTests: XCTestCase {
    func testAnsweredCallsAreCompletedUnlessTheyFailed() {
        for direction in [CallDirection.incoming, .outgoing] {
            XCTAssertEqual(CallOutcome.resolve(direction: direction, answered: true, ending: .remoteHangup), .completed)
            XCTAssertEqual(CallOutcome.resolve(direction: direction, answered: true, ending: .localHangup), .completed)
            XCTAssertEqual(CallOutcome.resolve(direction: direction, answered: true, ending: .failure), .failed)
        }
    }

    func testUnansweredIncomingCalls() {
        XCTAssertEqual(CallOutcome.resolve(direction: .incoming, answered: false, ending: .localHangup), .declined)
        XCTAssertEqual(CallOutcome.resolve(direction: .incoming, answered: false, ending: .remoteHangup), .missed)
        XCTAssertEqual(CallOutcome.resolve(direction: .incoming, answered: false, ending: .timeout), .missed)
        XCTAssertEqual(CallOutcome.resolve(direction: .incoming, answered: false, ending: .answeredElsewhere), .answeredElsewhere)
    }

    func testUnansweredOutgoingCalls() {
        XCTAssertEqual(CallOutcome.resolve(direction: .outgoing, answered: false, ending: .localHangup), .cancelled)
        XCTAssertEqual(CallOutcome.resolve(direction: .outgoing, answered: false, ending: .remoteDeclined), .declined)
        XCTAssertEqual(CallOutcome.resolve(direction: .outgoing, answered: false, ending: .timeout), .unanswered)
        XCTAssertEqual(CallOutcome.resolve(direction: .outgoing, answered: false, ending: .failure), .failed)
    }

    func testDurationFormatting() {
        XCTAssertEqual(CallRecord.formatDuration(5), "0:05")
        XCTAssertEqual(CallRecord.formatDuration(125), "2:05")
        XCTAssertEqual(CallRecord.formatDuration(3723), "1:02:03")
    }
}

final class ContactTrustTests: XCTestCase {
    func testOnlyContactsWithASubscriptionAreTrusted() {
        func contact(_ subscription: ContactSubscription, ask: Bool = false) -> Contact {
            Contact(accountId: 1, jid: "a@example.org", subscription: subscription, ask: ask)
        }
        XCTAssertFalse(contact(.none).isTrusted)
        XCTAssertFalse(contact(.none, ask: true).isTrusted)
        for subscription in [ContactSubscription.to, .from, .both] {
            XCTAssertTrue(contact(subscription).isTrusted)
        }
    }

    func testFilesAreFetchedOnTheWordOfTrustedSendersOnly() async throws {
        let store = ChatStore(database: try MintzoDatabase.inMemory())
        let accountId = try await store.upsertAccount(jid: "me@example.org").id!
        try await store.upsertContact(Contact(accountId: accountId, jid: "friend@example.org", subscription: .both))

        func file(
            in conversation: String, kind: ConversationKind = .chat, from sender: String? = nil,
            direction: MessageDirection = .incoming
        ) async throws -> Attachment {
            let id = UUID().uuidString
            let draft = AttachmentDraft(url: "https://up.example.org/\(id).jpg", mimeType: "image/jpeg", fileName: "a.jpg")
            let message = try await store.ingest(
                IncomingMessage(
                    accountId: accountId, conversationJid: conversation, kind: kind, stanzaId: id,
                    senderJid: sender ?? conversation, direction: direction, body: "", sentAt: Date(),
                    attachments: [draft])
            ).message
            return try await store.database.writer.read {
                try Attachment.filter(Column("messageId") == message.id!).fetchOne($0)!
            }
        }

        let fromFriend = try await file(in: "friend@example.org")
        let fromStranger = try await file(in: "stranger@example.org")
        let fromMember = try await file(in: "room@conference.example.org", kind: .groupchat, from: "room@conference.example.org/eve")
        let fromMe = try await file(in: "stranger@example.org", from: "me@example.org", direction: .outgoing)
        let trustedFriend = try await store.isTrustedSource(of: fromFriend)
        let trustedStranger = try await store.isTrustedSource(of: fromStranger)
        let trustedMember = try await store.isTrustedSource(of: fromMember)
        let trustedMe = try await store.isTrustedSource(of: fromMe)
        XCTAssertTrue(trustedFriend)
        XCTAssertFalse(trustedStranger)
        XCTAssertTrue(trustedMember)
        XCTAssertTrue(trustedMe)
    }
}

final class CallLogStoreTests: XCTestCase {
    private var store: ChatStore!
    private var accountId: Int64!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        accountId = try await store.upsertAccount(jid: "me@example.org").id!
    }

    private func record(_ sid: String, at offset: TimeInterval, outcome: CallOutcome = .completed) -> CallRecord {
        CallRecord(
            accountId: accountId, sid: sid, peerJid: "alice@example.org", direction: .incoming, media: .audio,
            outcome: outcome, startedAt: t0 + offset, connectedAt: outcome == .completed ? t0 + offset + 2 : nil,
            endedAt: t0 + offset + 62)
    }

    func testCallsAreListedNewestFirstWithTheirDuration() async throws {
        try await store.logCall(record("a", at: 0))
        try await store.logCall(record("b", at: 100, outcome: .missed))
        let calls = try await store.calls(accountId: accountId)
        XCTAssertEqual(calls.map(\.sid), ["b", "a"])
        XCTAssertNil(calls[0].duration)
        XCTAssertEqual(calls[1].duration, 60)
    }

    func testTheSameCallIsOnlyLoggedOnce() async throws {
        try await store.logCall(record("a", at: 0, outcome: .missed))
        try await store.logCall(record("a", at: 0, outcome: .declined))
        let calls = try await store.calls(accountId: accountId)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].outcome, .missed)
    }

    func testDeletingAndClearing() async throws {
        try await store.logCall(record("a", at: 0))
        try await store.logCall(record("b", at: 100))
        try await store.deleteCall(accountId: accountId, sid: "a")
        var calls = try await store.calls(accountId: accountId)
        XCTAssertEqual(calls.map(\.sid), ["b"])
        try await store.clearCalls(accountId: accountId)
        calls = try await store.calls(accountId: accountId)
        XCTAssertTrue(calls.isEmpty)
    }

    func testStreamEmitsWhenACallIsLogged() async throws {
        var iterator = store.callsStream(accountId: accountId).makeAsyncIterator()
        let initial = try await iterator.next()
        XCTAssertEqual(initial?.count, 0)
        try await store.logCall(record("a", at: 0))
        let updated = try await iterator.next()
        XCTAssertEqual(updated?.map(\.sid), ["a"])
    }
}

final class IceServerURLTests: XCTestCase {
    func testStunAndTurnUrls() {
        XCTAssertEqual(IceServerURL.make(type: "stun", host: "s.example.org", port: 3478, transport: "udp", hasUsername: false), "stun:s.example.org:3478")
        XCTAssertEqual(IceServerURL.make(type: "turn", host: "t.example.org", port: 3478, transport: "udp", hasUsername: true), "turn:t.example.org:3478?transport=udp")
        XCTAssertEqual(IceServerURL.make(type: "turn", host: "t.example.org", port: nil, transport: nil, hasUsername: true), "turn:t.example.org")
    }

    func testTlsNeedsTcpAndTurnNeedsCredentials() {
        XCTAssertNil(IceServerURL.make(type: "turns", host: "t.example.org", port: 5349, transport: "udp", hasUsername: true))
        XCTAssertEqual(IceServerURL.make(type: "turns", host: "t.example.org", port: 5349, transport: "tcp", hasUsername: true), "turns:t.example.org:5349?transport=tcp")
        XCTAssertNil(IceServerURL.make(type: "turn", host: "t.example.org", port: 3478, transport: "udp", hasUsername: false))
        XCTAssertNil(IceServerURL.make(type: "ftp", host: "x", port: nil, transport: nil, hasUsername: true))
    }

    func testIPv6HostsAreBracketed() {
        XCTAssertEqual(IceServerURL.make(type: "stun", host: "2001:db8::1", port: 3478, transport: nil, hasUsername: false), "stun:[2001:db8::1]:3478")
    }
}

final class SDPSummaryTests: XCTestCase {
    private let offer = [
        "v=0", "o=- 1 2 IN IP4 127.0.0.1", "s=-", "t=0 0", "a=group:BUNDLE 0 1",
        "m=audio 9 UDP/TLS/RTP/SAVPF 111 63 126", "c=IN IP4 0.0.0.0", "a=ice-ufrag:secret", "a=fingerprint:sha-256 AA:BB",
        "a=rtpmap:111 opus/48000/2", "a=rtpmap:63 red/48000/2", "a=rtpmap:126 telephone-event/8000",
        "m=video 9 UDP/TLS/RTP/SAVPF 96 97 102 103", "a=rtpmap:96 VP8/90000", "a=rtpmap:97 rtx/90000",
        "a=rtpmap:102 H264/90000", "a=rtpmap:103 H264/90000",
    ].joined(separator: "\r\n")

    func testListsSectionsCodecsAndBundleWithoutCredentials() {
        let text = SDPSummary.describe(offer)
        XCTAssertEqual(text, "audio[opus red telephone-event] video[VP8 rtx H264] bundle(0 1)")
        XCTAssertFalse(text.contains("secret"))
        XCTAssertFalse(text.contains("AA:BB"))
    }

    func testRejectedSectionsAndMissingMedia() {
        XCTAssertEqual(SDPSummary.describe("m=video 0 UDP/TLS/RTP/SAVPF 96\na=rtpmap:96 VP8/90000"), "video[VP8] rejected")
        XCTAssertEqual(SDPSummary.describe("v=0\ns=-"), "no media sections")
    }

    func testCountsOnlySectionsInUse() {
        XCTAssertEqual(SDPSummary.activeMediaSections(in: offer), 2)
        XCTAssertEqual(SDPSummary.activeMediaSections(in: ""), 0)
        let withRejected = ["m=audio 9 X 111", "a=mid:0", "m=video 0 X 96", "a=mid:1", "m=audio 9 X 8", "m=video 0 X 96", "a=bundle-only"]
            .joined(separator: "\n")
        XCTAssertEqual(SDPSummary.activeMediaSections(in: withRejected), 3)
    }

    func testBundleOnlySectionsAreNotRejected() {
        XCTAssertEqual(SDPSummary.describe("m=audio 9 X 111\nm=video 0 X 96\na=bundle-only"), "audio[] video[]")
    }

    func testHostileInputStaysShortAndPlain() {
        let codecs = (0..<500).map { "a=rtpmap:\($0) <b>codec\($0)\u{202E}/90000" }.joined(separator: "\n")
        let payloads = (0..<500).map(String.init).joined(separator: " ")
        let text = SDPSummary.describe("m=video 9 X \(payloads)\n\(codecs)")
        XCTAssertLessThanOrEqual(text.count, SDPSummary.maxLength)
        XCTAssertFalse(text.contains("<"))
        XCTAssertFalse(text.contains("\u{202E}"))
    }
}

final class SDPBundleTransportTests: XCTestCase {
    private func sdp(_ lines: [String]) -> String { lines.joined(separator: "\r\n") + "\r\n" }

    func testSectionsWithoutTransportInheritItFromTheFirst() {
        let input = sdp([
            "v=0", "o=- 1 2 IN IP4 127.0.0.1", "a=group:BUNDLE 0 1",
            "m=audio 9 X 111", "a=mid:0", "a=ice-ufrag:u", "a=ice-pwd:p", "a=fingerprint:sha-256 AA", "a=setup:actpass",
            "m=video 0 X 96", "a=mid:1", "a=bundle-only",
        ])
        let output = SDPBundleTransport.inheritingTransport(input)
        XCTAssertEqual(output, sdp([
            "v=0", "o=- 1 2 IN IP4 127.0.0.1", "a=group:BUNDLE 0 1",
            "m=audio 9 X 111", "a=mid:0", "a=ice-ufrag:u", "a=ice-pwd:p", "a=fingerprint:sha-256 AA", "a=setup:actpass",
            "m=video 0 X 96", "a=mid:1", "a=bundle-only", "a=ice-ufrag:u", "a=ice-pwd:p", "a=fingerprint:sha-256 AA", "a=setup:actpass",
        ]))
    }

    func testSessionLevelAttributesAreInheritedAndOwnOnesKept() {
        let input = sdp([
            "v=0", "a=group:BUNDLE 0 1", "a=fingerprint:sha-256 SESSION",
            "m=audio 9 X 111", "a=ice-ufrag:u1", "a=ice-pwd:p1",
            "m=video 9 X 96", "a=ice-ufrag:u2", "a=ice-pwd:p2", "a=fingerprint:sha-256 OWN",
        ])
        let output = SDPBundleTransport.inheritingTransport(input)
        XCTAssertTrue(output.contains("a=ice-pwd:p1\r\na=fingerprint:sha-256 SESSION\r\nm=video"))
        XCTAssertTrue(output.contains("a=ice-ufrag:u2\r\na=ice-pwd:p2\r\na=fingerprint:sha-256 OWN\r\n"))
        XCTAssertFalse(output.contains("u1\r\na=ice-pwd:p1\r\na=ice-ufrag"))
    }

    func testUnbundledOrCompleteInputIsUnchanged() {
        let plain = sdp(["v=0", "m=audio 9 X 111", "a=ice-ufrag:u", "m=video 9 X 96"])
        XCTAssertEqual(SDPBundleTransport.inheritingTransport(plain), plain)
        let complete = sdp(["v=0", "a=group:BUNDLE 0 1", "m=audio 9 X 111", "a=ice-ufrag:u", "m=video 9 X 96", "a=ice-ufrag:u"])
        XCTAssertEqual(SDPBundleTransport.inheritingTransport(complete), complete)
        XCTAssertEqual(SDPBundleTransport.inheritingTransport(""), "")
    }

    func testNoTrailingLineBreakKeepsTheFormat() {
        let input = ["v=0", "a=group:BUNDLE 0 1", "m=audio 9 X 111", "a=ice-pwd:p", "m=video 9 X 96"].joined(separator: "\r\n")
        XCTAssertEqual(
            SDPBundleTransport.inheritingTransport(input),
            ["v=0", "a=group:BUNDLE 0 1", "m=audio 9 X 111", "a=ice-pwd:p", "m=video 9 X 96", "a=ice-pwd:p"].joined(separator: "\r\n"))
    }
}
