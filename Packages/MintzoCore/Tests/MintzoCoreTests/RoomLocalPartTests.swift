import XCTest

@testable import MintzoCore

final class RoomLocalPartTests: XCTestCase {
    func testNothingTypedMeansARandomAddress() {
        XCTAssertEqual(RoomLocalPart.parse(""), .random)
        XCTAssertEqual(RoomLocalPart.parse("  \n"), .random)
    }

    func testAnAddressIsTrimmedAndLowered() {
        XCTAssertEqual(RoomLocalPart.parse(" Mintzo "), .custom("mintzo"))
        XCTAssertEqual(RoomLocalPart.parse("help.desk_2-eu"), .custom("help.desk_2-eu"))
        XCTAssertEqual(RoomLocalPart.parse("7"), .custom("7"))
    }

    func testCharactersThatNeedEscapingOrBreakAddressesAreRefused() {
        for text in [
            "mintzo@groups.example.org", "my room", "a/b", "a:b", "a&b", "a'b", "a\"b", "a<b", "a>b", "a%20b", "a#b", "a?b",
            "café", "канал", "チャンネル", "-mintzo", "mintzo-", ".mintzo", "mintzo.", "_", "\u{1F600}",
        ] {
            XCTAssertEqual(RoomLocalPart.parse(text), .invalid, "\(text) must not be accepted")
        }
    }

    func testTheLengthIsLimited() {
        XCTAssertEqual(RoomLocalPart.parse(String(repeating: "a", count: 64)), .custom(String(repeating: "a", count: 64)))
        XCTAssertEqual(RoomLocalPart.parse(String(repeating: "a", count: 65)), .invalid)
    }
}
