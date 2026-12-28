import XCTest

@testable import MintzoCore

final class LingerWindowTests: XCTestCase {
    private let first = Date(timeIntervalSince1970: 1_000_000)

    func testEveryPushMovesTheEndUpToTheCapCountedFromTheFirstOne() {
        var window = LingerWindow(began: first)
        XCTAssertEqual(window.until, first.addingTimeInterval(10))

        window.notePush(at: first.addingTimeInterval(5))
        XCTAssertEqual(window.until, first.addingTimeInterval(15))

        window.notePush(at: first.addingTimeInterval(12))
        XCTAssertEqual(window.until, first.addingTimeInterval(18), "the cap is counted from the first push")

        window.notePush(at: first.addingTimeInterval(16))
        XCTAssertEqual(window.until, first.addingTimeInterval(18))
    }

    func testThePushThatComesLateIsLeftToTheNextSession() {
        let window = LingerWindow(began: first)
        XCTAssertTrue(window.canTakePush(at: first.addingTimeInterval(6)), "4 s are left")
        XCTAssertFalse(window.canTakePush(at: first.addingTimeInterval(7)), "3 s are not enough")
        XCTAssertFalse(window.canTakePush(at: first.addingTimeInterval(11)), "the window is over")

        var capped = LingerWindow(began: first)
        capped.notePush(at: first.addingTimeInterval(12))
        XCTAssertTrue(capped.canTakePush(at: first.addingTimeInterval(14)), "4 s are left before the cap")
        XCTAssertFalse(capped.canTakePush(at: first.addingTimeInterval(15.5)), "only 2.5 s are left before the cap")
    }

    func testAnOlderPushNeverShortensTheWindow() {
        var window = LingerWindow(began: first)
        window.notePush(at: first.addingTimeInterval(8))
        window.notePush(at: first.addingTimeInterval(2))
        XCTAssertEqual(window.until, first.addingTimeInterval(18))
    }
}
