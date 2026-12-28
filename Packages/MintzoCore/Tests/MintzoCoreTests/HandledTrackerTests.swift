import XCTest

@testable import MintzoCore

final class HandledTrackerTests: XCTestCase {
    func testStanzasHandledInOrderAdvanceTheCountOneByOne() {
        var tracker = HandledTracker()
        let first = tracker.receive()
        let second = tracker.receive()
        XCTAssertEqual([first, second], [1, 2])
        XCTAssertEqual(tracker.handled, 0)
        XCTAssertEqual(tracker.outstanding, 2)

        tracker.complete(first)
        XCTAssertEqual(tracker.handled, 1)
        tracker.complete(second)
        XCTAssertEqual(tracker.handled, 2)
        XCTAssertEqual(tracker.outstanding, 0)
    }

    func testTheCountStopsAtTheFirstStanzaStillBeingHandled() {
        var tracker = HandledTracker()
        let stanzas = (0..<4).map { _ in tracker.receive() }

        tracker.complete(stanzas[2])
        tracker.complete(stanzas[1])
        XCTAssertEqual(tracker.handled, 0, "stanza 1 is still being stored: nothing may be acknowledged")

        tracker.complete(stanzas[0])
        XCTAssertEqual(tracker.handled, 3, "the ones that finished ahead are covered once the gap closes")
        XCTAssertEqual(tracker.outstanding, 1)

        tracker.complete(stanzas[3])
        XCTAssertEqual(tracker.handled, 4)
    }

    func testANumberThatWasNotIssuedOrIsCoveredAlreadyChangesNothing() {
        var tracker = HandledTracker(handled: 10)
        XCTAssertEqual(tracker.receive(), 11)

        tracker.complete(5)
        tracker.complete(10)
        tracker.complete(13)
        XCTAssertEqual(tracker.handled, 10)

        tracker.complete(11)
        tracker.complete(11)
        XCTAssertEqual(tracker.handled, 11)
        XCTAssertEqual(tracker, HandledTracker(handled: 11))
    }

    func testTheCountsWrapAroundLikeThoseOfTheProtocol() {
        var tracker = HandledTracker(handled: UInt32.max - 1)
        let first = tracker.receive()
        let second = tracker.receive()
        let third = tracker.receive()
        XCTAssertEqual([first, second, third], [UInt32.max, 0, 1])
        XCTAssertEqual(tracker.outstanding, 3)

        tracker.complete(third)
        tracker.complete(second)
        XCTAssertEqual(tracker.handled, UInt32.max - 1)
        tracker.complete(first)
        XCTAssertEqual(tracker.handled, 1)
        XCTAssertEqual(tracker.outstanding, 0)
    }

    func testAResumedSessionStartsFromTheCountTheServerHolds() {
        var tracker = HandledTracker()
        tracker.receive()
        tracker.reset(to: 40)
        XCTAssertEqual(tracker.handled, 40)
        XCTAssertEqual(tracker.outstanding, 0)
        XCTAssertEqual(tracker.receive(), 41)
    }
}
