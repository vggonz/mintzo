import XCTest
@testable import MintzoCore

final class ReplySwipeMathTests: XCTestCase {
    private let ltr = -1.0
    private let rtl = 1.0

    func testSmallMovementsAreUndecided() {
        XCTAssertEqual(ReplySwipeMath.verdict(dx: 0, dy: 0, leadingSign: ltr), .undecided)
        XCTAssertEqual(ReplySwipeMath.verdict(dx: -3, dy: 2, leadingSign: ltr), .undecided)
    }

    func testASidewaysMoveTowardTheLeadingEdgeIsASwipe() {
        XCTAssertEqual(ReplySwipeMath.verdict(dx: -10, dy: 2, leadingSign: ltr), .swipe)
        XCTAssertEqual(ReplySwipeMath.verdict(dx: 10, dy: -2, leadingSign: rtl), .swipe)
    }

    func testVerticalAndDiagonalMovesStepAsideForTheScroll() {
        XCTAssertEqual(ReplySwipeMath.verdict(dx: -2, dy: 10, leadingSign: ltr), .scroll)
        XCTAssertEqual(ReplySwipeMath.verdict(dx: -8, dy: 8, leadingSign: ltr), .scroll)
        // Just under the 1.5 ratio.
        XCTAssertEqual(ReplySwipeMath.verdict(dx: -12, dy: 8, leadingSign: ltr), .scroll)
        XCTAssertEqual(ReplySwipeMath.verdict(dx: -13, dy: 8, leadingSign: ltr), .swipe)
    }

    func testTheDirectionOfIOSGoingBackIsLeftAlone() {
        XCTAssertEqual(ReplySwipeMath.verdict(dx: 20, dy: 0, leadingSign: ltr), .scroll)
        XCTAssertEqual(ReplySwipeMath.verdict(dx: -20, dy: 0, leadingSign: rtl), .scroll)
    }

    func testPullOnlyCountsTheLeadingDirection() {
        XCTAssertEqual(ReplySwipeMath.pull(dx: -30, leadingSign: ltr), 30)
        XCTAssertEqual(ReplySwipeMath.pull(dx: 30, leadingSign: ltr), 0)
        XCTAssertEqual(ReplySwipeMath.pull(dx: 30, leadingSign: rtl), 30)
    }

    func testTheRowFollowsTheFingerThenTires() {
        XCTAssertEqual(ReplySwipeMath.travel(pull: 0), 0)
        XCTAssertEqual(ReplySwipeMath.travel(pull: 40), 40)
        XCTAssertEqual(ReplySwipeMath.travel(pull: 60), 60)
        XCTAssertEqual(ReplySwipeMath.travel(pull: 80), 65, accuracy: 0.0001)
        XCTAssertEqual(ReplySwipeMath.travel(pull: 400), ReplySwipeMath.limit)
        XCTAssertEqual(ReplySwipeMath.travel(pull: -5), 0)
    }

    func testProgressAndArming() {
        XCTAssertEqual(ReplySwipeMath.progress(pull: 30), 0.5, accuracy: 0.0001)
        XCTAssertEqual(ReplySwipeMath.progress(pull: 200), 1)
        XCTAssertEqual(ReplySwipeMath.progress(pull: -1), 0)
        XCTAssertFalse(ReplySwipeMath.isArmed(pull: 59.9))
        XCTAssertTrue(ReplySwipeMath.isArmed(pull: 60))
    }
}
