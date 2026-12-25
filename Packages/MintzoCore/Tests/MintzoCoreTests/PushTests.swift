import XCTest

@testable import MintzoCore

final class PushTests: XCTestCase {
    private let token = String(repeating: "ab", count: 32)
    private let service = "push.chat.example.org"

    private func registration(_ token: String? = nil) -> PushRegistration {
        PushRegistration(serviceJid: service, token: token ?? self.token)!
    }

    func testTokenIsLowercaseHexOfTheBytes() {
        XCTAssertEqual(PushToken.hex(from: Data([0x00, 0x0f, 0xA0, 0xff])), "000fa0ff")
        XCTAssertEqual(PushToken.hex(from: Data(repeating: 0xAB, count: 32)), token)
    }

    func testRegistrationRejectsTokensTheAppServerWouldIgnore() {
        XCTAssertNotNil(PushRegistration(serviceJid: service, token: token.uppercased()))
        XCTAssertEqual(PushRegistration(serviceJid: service, token: token.uppercased())?.token, token)
        XCTAssertNil(PushRegistration(serviceJid: service, token: String(token.dropLast(2))))
        XCTAssertNil(PushRegistration(serviceJid: service, token: String(repeating: "g", count: 64)))
        XCTAssertNil(PushRegistration(serviceJid: service, token: String(repeating: "a", count: 514)))
        XCTAssertNil(PushRegistration(serviceJid: service, token: String(repeating: "a", count: 65)))
    }

    func testRegistrationNeedsAPlainDomainAsService() {
        XCTAssertEqual(PushRegistration(serviceJid: " Push.Chat.Example.org ", token: token)?.serviceJid, service)
        XCTAssertNil(PushRegistration(serviceJid: "user@example.org", token: token))
        XCTAssertNil(PushRegistration(serviceJid: "push.example.org/res", token: token))
        XCTAssertNil(PushRegistration(serviceJid: "", token: token))
    }

    func testEnablesOnceTheServerIsKnownToSupportPush() {
        let wanted = registration()
        func action(known: Bool, supports: Bool, connected: Bool = true, registered: PushRegistration? = nil) -> PushSync.Action {
            PushSync.next(
                wanted: wanted, registered: registered, connected: connected, serverKnown: known, serverSupportsPush: supports)
        }
        XCTAssertEqual(action(known: true, supports: true), .enable(wanted, replacing: nil))
        XCTAssertEqual(action(known: false, supports: false), .none)
        XCTAssertEqual(action(known: true, supports: false), .none)
        XCTAssertEqual(action(known: true, supports: true, connected: false), .none)
        XCTAssertEqual(action(known: true, supports: true, registered: wanted), .none)
    }

    func testChangedTokenReplacesTheOldRegistration() {
        let old = registration(String(repeating: "01", count: 32))
        let new = registration()
        XCTAssertEqual(
            PushSync.next(wanted: new, registered: old, connected: true, serverKnown: true, serverSupportsPush: true),
            .enable(new, replacing: old))
    }

    func testSwitchingOffDisablesWhatWasRegistered() {
        let registered = registration()
        XCTAssertEqual(
            PushSync.next(wanted: nil, registered: registered, connected: true, serverKnown: true, serverSupportsPush: true),
            .disable(registered))
        XCTAssertEqual(
            PushSync.next(wanted: nil, registered: nil, connected: true, serverKnown: true, serverSupportsPush: true), .none)
        XCTAssertEqual(
            PushSync.next(wanted: nil, registered: registered, connected: false, serverKnown: false, serverSupportsPush: false),
            .none)
    }

    func testWhatTheServerHeldFromEarlierStreamsIsStillRemoved() {
        let held = registration()
        XCTAssertEqual(
            PushSync.next(
                wanted: nil, registered: nil, known: held, connected: true, serverKnown: false, serverSupportsPush: false),
            .disable(held))
        let new = registration(String(repeating: "01", count: 32))
        XCTAssertEqual(
            PushSync.next(
                wanted: new, registered: nil, known: held, connected: true, serverKnown: true, serverSupportsPush: true),
            .enable(new, replacing: held))
        XCTAssertEqual(
            PushSync.next(
                wanted: held, registered: nil, known: held, connected: true, serverKnown: true, serverSupportsPush: true),
            .enable(held, replacing: nil))
    }

    func testRegistrationRoundTripsThroughItsStorageValue() {
        let original = registration()
        XCTAssertEqual(PushRegistration(storageValue: original.storageValue), original)
        XCTAssertNil(PushRegistration(storageValue: ""))
        XCTAssertNil(PushRegistration(storageValue: "push.chat.example.org"))
        XCTAssertNil(PushRegistration(storageValue: "push.chat.example.org short"))
    }

    func testRefusedRegistrationIsNotRepeated() {
        XCTAssertEqual(
            PushSync.next(
                wanted: registration(), registered: nil, connected: true, serverKnown: true, serverSupportsPush: true,
                refused: true),
            .none)
    }

    func testAChangedMuteListIsRegisteredAgainWithoutRemovingTheRegistration() {
        let registered = registration()
        func action(wanted: [String], held: [String], filters: Bool = true) -> PushSync.Action {
            PushSync.next(
                wanted: registered, registered: registered, known: registered, connected: true, serverKnown: true,
                serverSupportsPush: true, mutedWanted: wanted, mutedRegistered: held, serverFiltersMuted: filters)
        }
        XCTAssertEqual(action(wanted: ["a@rooms.example.org"], held: []), .enable(registered, replacing: nil))
        XCTAssertEqual(action(wanted: [], held: ["a@rooms.example.org"]), .enable(registered, replacing: nil))
        XCTAssertEqual(action(wanted: ["a@rooms.example.org"], held: ["a@rooms.example.org"]), .none)
        XCTAssertEqual(
            action(wanted: ["a@rooms.example.org"], held: [], filters: false), .none,
            "a server that cannot filter has nothing to be told")
    }

    func testOnlyGroupsMutedWithoutAnEndAreLeftToTheServer() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func conversation(_ jid: String, _ kind: ConversationKind, muted: Date?) -> Conversation {
            Conversation(accountId: 1, jid: jid, kind: kind, mutedUntil: muted)
        }
        let list = [
            conversation("b@rooms.example.org", .groupchat, muted: .distantFuture),
            conversation("A@rooms.example.org", .groupchat, muted: .distantFuture),
            conversation("week@rooms.example.org", .groupchat, muted: now.addingTimeInterval(7 * 24 * 3600)),
            conversation("open@rooms.example.org", .groupchat, muted: nil),
            conversation("bob@example.org", .chat, muted: .distantFuture),
        ]
        XCTAssertEqual(PushFilter.mutedJids(in: list, at: now), ["a@rooms.example.org", "b@rooms.example.org"])
        XCTAssertEqual(PushFilter.mutedJids(in: [], at: now), [])
    }

    func testStatusExplainsWhyPushIsNotActive() {
        let wanted = registration()
        func status(
            _ wanted: PushRegistration?, registered: PushRegistration? = nil, connected: Bool = true, known: Bool = true,
            supports: Bool = true, failure: String? = nil
        ) -> PushStatus {
            PushSync.status(
                wanted: wanted, registered: registered, connected: connected, serverKnown: known, serverSupportsPush: supports,
                failure: failure)
        }
        XCTAssertEqual(status(nil), .off)
        XCTAssertEqual(status(wanted, registered: wanted), .active)
        XCTAssertEqual(status(wanted, connected: false), .waiting)
        XCTAssertEqual(status(wanted, known: false, supports: false), .waiting)
        XCTAssertEqual(status(wanted, supports: false), .unsupported)
        XCTAssertEqual(status(wanted), .waiting)
        XCTAssertEqual(status(wanted, failure: "service-unavailable"), .failed("service-unavailable"))
    }
}
