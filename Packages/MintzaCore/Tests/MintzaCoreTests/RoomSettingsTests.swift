import XCTest

@testable import MintzaCore

final class RoomSettingsTests: XCTestCase {
    func testLosingMembersOnlyOrAddressesBreaksEncryption() {
        let private_ = RoomSettings(isMembersOnly: true, showsAddressesToEveryone: true)
        XCTAssertTrue(RoomSettings(isMembersOnly: false, showsAddressesToEveryone: true).breaksEncryption(comparedTo: private_))
        XCTAssertTrue(RoomSettings(isMembersOnly: true, showsAddressesToEveryone: false).breaksEncryption(comparedTo: private_))
        XCTAssertFalse(RoomSettings(isMembersOnly: true, showsAddressesToEveryone: true).breaksEncryption(comparedTo: private_))
    }

    func testRoomsThatWereNeverPrivateOrWereNotOfferedTheSettingAreNotWarnedAbout() {
        let open = RoomSettings(isMembersOnly: false, showsAddressesToEveryone: false)
        XCTAssertFalse(RoomSettings(isMembersOnly: false, showsAddressesToEveryone: false).breaksEncryption(comparedTo: open))
        XCTAssertFalse(RoomSettings(isMembersOnly: nil).breaksEncryption(comparedTo: RoomSettings(isMembersOnly: nil)))
        XCTAssertFalse(RoomSettings(isMembersOnly: true).breaksEncryption(comparedTo: open))
    }

    func testTheNameCannotBeBlank() {
        XCTAssertTrue(RoomSettings(name: nil).isValid)
        XCTAssertTrue(RoomSettings(name: " Team ").isValid)
        XCTAssertFalse(RoomSettings(name: "  \n").isValid)
        XCTAssertEqual(RoomSettings(name: " Team ", description: "\nHello ").trimmed.name, "Team")
        XCTAssertEqual(RoomSettings(name: " Team ", description: "\nHello ").trimmed.description, "Hello")
    }

    func testWhoMayChangeAffiliations() {
        XCTAssertTrue(RoomRank.owner.mayChange(.owner))
        XCTAssertTrue(RoomRank.owner.mayChange(.admin))
        XCTAssertTrue(RoomRank.admin.mayChange(.member))
        XCTAssertTrue(RoomRank.admin.mayChange(.banned))
        XCTAssertFalse(RoomRank.admin.mayChange(.admin))
        XCTAssertFalse(RoomRank.admin.mayChange(.owner))
        XCTAssertFalse(RoomRank.member.mayChange(.none))
    }

    func testWhoMayRemoveSomeone() {
        XCTAssertTrue(RoomRank.admin.mayRemove(.member))
        XCTAssertTrue(RoomRank.member.mayRemove(.none))
        XCTAssertFalse(RoomRank.member.mayRemove(.member))
        XCTAssertFalse(RoomRank.admin.mayRemove(.owner))
        XCTAssertFalse(RoomRank.admin.mayRemove(.admin))
        XCTAssertTrue(RoomRank.owner.mayRemove(.admin))
    }
}
