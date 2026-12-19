import XCTest

@testable import MintzoCore

final class CallPushTests: XCTestCase {
    private let me = JID("me@example.org")!
    private let bob = JID("bob@example.org/phone")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func tracker() -> CallProposalTracker { CallProposalTracker(me: me) }

    private func propose(
        _ sid: String = "s1", media: [CallMediaKind] = [.audio], from: JID? = nil, secondsAgo: TimeInterval = 5
    ) -> (CallSignal, JID?, Date?) {
        (CallSignal(sid: sid, action: .propose(media: media)), from ?? bob, now.addingTimeInterval(-secondsAgo))
    }

    private func record(_ tracker: inout CallProposalTracker, _ item: (CallSignal, JID?, Date?)) {
        tracker.record(item.0, from: item.1, at: item.2)
    }

    // MARK: Tracker

    func testAFreshProposalIsOpenWithTheAddressItCameFrom() {
        var tracker = tracker()
        record(&tracker, propose(media: [.audio, .video]))
        let open = tracker.open(at: now)
        XCTAssertEqual(open.map(\.sid), ["s1"])
        XCTAssertEqual(open.first?.peer, "bob@example.org")
        XCTAssertEqual(open.first?.caller, "bob@example.org/phone")
        XCTAssertEqual(open.first?.media, .video)
    }

    func testOldProposalsAreNotWorthRingingFor() {
        var tracker = tracker()
        record(&tracker, propose(secondsAgo: PushCall.maxAge + 1))
        XCTAssertTrue(tracker.open(at: now).isEmpty)
    }

    func testProposalsOfOurselvesAndWithoutTimeOrMediaAreIgnored() {
        var tracker = tracker()
        record(&tracker, propose("own", from: JID("me@example.org/other")))
        tracker.record(CallSignal(sid: "untimed", action: .propose(media: [.audio])), from: bob, at: nil)
        record(&tracker, propose("empty", media: []))
        tracker.record(CallSignal(sid: "anonymous", action: .propose(media: [.audio])), from: nil, at: now)
        XCTAssertTrue(tracker.open(at: now).isEmpty)
    }

    func testTheCallerCanTakeAProposalBack() {
        var tracker = tracker()
        record(&tracker, propose())
        tracker.record(CallSignal(sid: "s1", action: .retract), from: bob, at: now)
        XCTAssertTrue(tracker.open(at: now).isEmpty)
    }

    func testSomeoneElseCannotTakeAProposalBack() {
        var tracker = tracker()
        record(&tracker, propose())
        tracker.record(CallSignal(sid: "s1", action: .retract), from: JID("eve@example.org"), at: now)
        tracker.record(CallSignal(sid: "s1", action: .retract), from: me, at: now)
        XCTAssertEqual(tracker.open(at: now).map(\.sid), ["s1"])
    }

    func testAnotherDeviceOfOursAnsweringClosesTheProposal() {
        for action in [CallSignal.Action.proceed, .accept, .reject] {
            var tracker = tracker()
            record(&tracker, propose())
            tracker.record(CallSignal(sid: "s1", action: action), from: JID("me@example.org/tablet"), at: now)
            XCTAssertTrue(tracker.open(at: now).isEmpty, "\(action)")
        }
    }

    func testTheCallerCannotAnswerForUs() {
        var tracker = tracker()
        record(&tracker, propose())
        for action in [CallSignal.Action.proceed, .accept, .reject] {
            tracker.record(CallSignal(sid: "s1", action: action), from: bob, at: now)
        }
        XCTAssertEqual(tracker.open(at: now).map(\.sid), ["s1"])
    }

    func testTheNewestOpenProposalComesFirst() {
        var tracker = tracker()
        record(&tracker, propose("old", secondsAgo: 30))
        record(&tracker, propose("new", secondsAgo: 2))
        record(&tracker, propose("older", secondsAgo: 60))
        XCTAssertEqual(tracker.open(at: now).map(\.sid), ["new", "old", "older"])
    }

    // MARK: Payload

    private func call() -> PushCall {
        PushCall(
            sid: "s1", peer: "bob@example.org", caller: "bob@example.org/phone", media: .video,
            sentAt: Date(timeIntervalSince1970: 1_799_999_990), account: "me@example.org")
    }

    func testPayloadRoundTrips() {
        let original = call()
        XCTAssertEqual(PushCall(payload: original.payload), original)
    }

    func testTheCallerNameTravelsWithTheCallWhenThereIsOne() {
        var named = call()
        named.name = "Bob"
        XCTAssertEqual(PushCall(payload: named.payload)?.name, "Bob")
        XCTAssertNil(PushCall(payload: call().payload)?.name)
        named.name = ""
        XCTAssertNil(PushCall(payload: named.payload)?.name)
    }

    func testPayloadHoldsOnlyPropertyListTypes() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: call().payload, format: .binary, options: 0)
        let decoded = try PropertyListSerialization.propertyList(from: data, format: nil) as? [AnyHashable: Any]
        XCTAssertEqual(decoded.flatMap(PushCall.init(payload:)), call())
    }

    func testPayloadsOfOtherPushesOrDamagedOnesAreRejected() {
        XCTAssertNil(PushCall(payload: [:]))
        XCTAssertNil(PushCall(payload: ["aps": ["alert": "hi"]]))
        for key in ["mintzo.call", "sid", "peer", "from", "media", "sentAt", "account"] {
            var payload = call().payload
            payload[key] = nil
            XCTAssertNil(PushCall(payload: payload), key)
        }
        var odd = call().payload
        odd["media"] = "hologram"
        XCTAssertNil(PushCall(payload: odd))
        odd = call().payload
        odd["mintzo.call"] = 2
        XCTAssertNil(PushCall(payload: odd))
    }

    func testStalenessFollowsTheProposalTime() {
        let call = call()
        XCTAssertFalse(call.isStale(now: call.sentAt.addingTimeInterval(PushCall.maxAge)))
        XCTAssertTrue(call.isStale(now: call.sentAt.addingTimeInterval(PushCall.maxAge + 1)))
    }

    // MARK: Ledger

    private func defaults() -> UserDefaults {
        let name = "mintzo.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        addTeardownBlock { suite.removePersistentDomain(forName: name) }
        return suite
    }

    func testLedgerRemembersACallForAWhile() {
        let ledger = CallLedger(defaults: defaults())
        XCTAssertFalse(ledger.contains("s1", now: now))
        ledger.record("s1", now: now)
        XCTAssertTrue(ledger.contains("s1", now: now.addingTimeInterval(CallLedger.retention)))
        XCTAssertFalse(ledger.contains("s1", now: now.addingTimeInterval(CallLedger.retention + 1)))
        XCTAssertFalse(ledger.contains("s2", now: now))
    }

    func testLedgerIsSharedByEveryoneUsingTheSameDefaults() {
        let suite = defaults()
        CallLedger(defaults: suite).record("s1", now: now)
        XCTAssertTrue(CallLedger(defaults: suite).contains("s1", now: now))
    }

    func testLedgerStaysSmall() {
        let ledger = CallLedger(defaults: defaults())
        for index in 0..<100 { ledger.record("s\(index)", now: now.addingTimeInterval(TimeInterval(index))) }
        let last = now.addingTimeInterval(99)
        XCTAssertTrue(ledger.contains("s99", now: last))
        XCTAssertFalse(ledger.contains("s0", now: last))
    }

    func testLedgerForgetsWhatHasExpired() {
        let suite = defaults()
        let ledger = CallLedger(defaults: suite)
        ledger.record("old", now: now)
        ledger.record("new", now: now.addingTimeInterval(CallLedger.retention + 60))
        let stored = suite.dictionary(forKey: CallLedger.defaultsKey) as? [String: Double]
        XCTAssertEqual(stored?.keys.sorted(), ["new"])
    }
}
