import XCTest

@testable import MintzoCore

final class RoomBrowseTests: XCTestCase {
    func testTheServiceIsTakenFromADomainALinkOrARoomAddress() {
        XCTAssertEqual(RoomBrowse.serviceAddress(from: " Conference.XMPP.jp "), "conference.xmpp.jp")
        XCTAssertEqual(RoomBrowse.serviceAddress(from: "xmpp:conference.xmpp.jp"), "conference.xmpp.jp")
        XCTAssertEqual(RoomBrowse.serviceAddress(from: "xmpp:room@conference.xmpp.jp?join"), "conference.xmpp.jp")
        XCTAssertEqual(RoomBrowse.serviceAddress(from: "room@conference.xmpp.jp/nick"), "conference.xmpp.jp")
        XCTAssertEqual(RoomBrowse.serviceAddress(from: "xmpp://conference.xmpp.jp"), "conference.xmpp.jp")
    }

    func testNothingUsableIsNotAService() {
        XCTAssertNil(RoomBrowse.serviceAddress(from: ""))
        XCTAssertNil(RoomBrowse.serviceAddress(from: "   "))
        XCTAssertNil(RoomBrowse.serviceAddress(from: "two words"))
        XCTAssertNil(RoomBrowse.serviceAddress(from: "room@"))
    }

    func testListedNamesMayCarryThePeopleCount() {
        XCTAssertEqual(RoomBrowse.splitListedName("Garden chat (12)").title, "Garden chat")
        XCTAssertEqual(RoomBrowse.splitListedName("Garden chat (12)").count, 12)
        XCTAssertNil(RoomBrowse.splitListedName("Garden chat").count)
        XCTAssertNil(RoomBrowse.splitListedName("Garden chat (live)").count)
        XCTAssertEqual(RoomBrowse.splitListedName("Garden chat (live)").title, "Garden chat (live)")
        XCTAssertNil(RoomBrowse.splitListedName("(12)").count)
        XCTAssertEqual(RoomBrowse.splitListedName("(12)").title, "(12)")
        XCTAssertNil(RoomBrowse.splitListedName("Year(2024)").count)
        XCTAssertNil(RoomBrowse.splitListedName("Big (1234567)").count)
    }

    func testTheTitleFallsBackToTheAddress() {
        XCTAssertEqual(PublicRoom(jid: "lounge@conference.example.org").title, "lounge")
        XCTAssertEqual(PublicRoom(jid: "lounge@conference.example.org", listedName: " ").title, "lounge")
        XCTAssertEqual(PublicRoom(jid: "a@b", listedName: "Lounge (3)").title, "Lounge")
    }

    func testTheRoomsOwnCountWinsOverTheListedOne() {
        var room = PublicRoom(jid: "a@b", listedName: "Lounge (3)")
        XCTAssertEqual(room.occupants, 3)
        room.details = PublicRoomDetails(occupants: 7)
        XCTAssertEqual(room.occupants, 7)
        room.details = PublicRoomDetails()
        XCTAssertEqual(room.occupants, 3)
    }

    func testRoomInformationIsReadFromFeaturesAndFormFields() {
        let details = PublicRoomDetails.parse(
            features: ["muc_public", "muc_membersonly", "muc_passwordprotected"],
            fields: [
                "muc#roominfo_description": [" Talk about plants "],
                "muc#roominfo_subject": [""],
                "muc#roominfo_occupants": ["42"],
                "muc#roominfo_lang": ["en"],
            ])
        XCTAssertEqual(details.description, "Talk about plants")
        XCTAssertNil(details.subject)
        XCTAssertEqual(details.occupants, 42)
        XCTAssertEqual(details.language, "en")
        XCTAssertTrue(details.isMembersOnly)
        XCTAssertTrue(details.isPasswordProtected)
        XCTAssertEqual(PublicRoomDetails.parse(features: [], fields: [:]), PublicRoomDetails())
        XCTAssertNil(PublicRoomDetails.parse(features: [], fields: ["muc#roominfo_occupants": ["many"]]).occupants)
        XCTAssertNil(PublicRoomDetails.parse(features: [], fields: ["muc#roominfo_occupants": ["-3"]]).occupants)
    }

    func testListedOpenRoomsAreChannelsAndMembersOnlyRoomsAreGroups() {
        XCTAssertEqual(PublicRoomDetails.parse(features: ["muc_public"], fields: [:]).kind, .channel)
        XCTAssertEqual(PublicRoomDetails.parse(features: ["muc_public", "muc_membersonly"], fields: [:]).kind, .group)
    }

    func testSearchNeedsEveryWordIgnoringCaseAndAccents() {
        let room = PublicRoom(
            jid: "cafe@conference.example.org", listedName: "Café de Madrid",
            details: PublicRoomDetails(description: "Charla en español", language: "es"))
        XCTAssertTrue(RoomBrowse.matches(room, query: ""))
        XCTAssertTrue(RoomBrowse.matches(room, query: "cafe madrid"))
        XCTAssertTrue(RoomBrowse.matches(room, query: "ESPANOL"))
        XCTAssertTrue(RoomBrowse.matches(room, query: "conference.example"))
        XCTAssertFalse(RoomBrowse.matches(room, query: "madrid paris"))
    }

    func testTheBusiestRoomsComeFirstAndUnknownSizesLast() {
        let rooms = [
            PublicRoom(jid: "z@s", listedName: "Zeta"),
            PublicRoom(jid: "b@s", listedName: "beta (5)"),
            PublicRoom(jid: "a@s", listedName: "Alpha (5)"),
            PublicRoom(jid: "c@s", listedName: "Gamma (50)"),
            PublicRoom(jid: "y@s", listedName: "Yankee"),
        ]
        XCTAssertEqual(RoomBrowse.sorted(rooms).map(\.jid), ["c@s", "a@s", "b@s", "y@s", "z@s"])
    }

    func testMergingKeepsWhatWasLearnedAndSkipsDuplicates() {
        var known = PublicRoom(jid: "a@s", listedName: "A")
        known.details = PublicRoomDetails(occupants: 4)
        let merged = RoomBrowse.merged([known], with: [PublicRoom(jid: "a@s", listedName: "A"), PublicRoom(jid: "b@s")])
        XCTAssertEqual(merged.map(\.jid), ["a@s", "b@s"])
        XCTAssertEqual(merged[0].details?.occupants, 4)
    }

    func testMergingStopsAtTheLimit() {
        let loaded = (0..<RoomBrowse.maxRooms - 1).map { PublicRoom(jid: "r\($0)@s") }
        let merged = RoomBrowse.merged(loaded, with: [PublicRoom(jid: "x@s"), PublicRoom(jid: "y@s")])
        XCTAssertEqual(merged.count, RoomBrowse.maxRooms)
    }

    func testTheNextPageIsAskedOnlyWhileThereIsMore() {
        // A full page and no total: keep going from the last item.
        XCTAssertEqual(
            RoomBrowse.nextPageMarker(requested: 100, received: 100, last: "r99", previous: nil, total: nil, loaded: 100), "r99")
        // A short page with no total is the end.
        XCTAssertNil(RoomBrowse.nextPageMarker(requested: 100, received: 40, last: "r39", previous: "r99", total: nil, loaded: 140))
        // A service that caps its pages is followed while the total says there is more.
        XCTAssertEqual(
            RoomBrowse.nextPageMarker(requested: 100, received: 50, last: "r49", previous: nil, total: 120, loaded: 50), "r49")
        XCTAssertNil(RoomBrowse.nextPageMarker(requested: 100, received: 50, last: "r119", previous: "r49", total: 120, loaded: 120))
        // No marker, an empty page, or the same marker again: stop, so a broken service cannot loop us.
        XCTAssertNil(RoomBrowse.nextPageMarker(requested: 100, received: 100, last: nil, previous: nil, total: nil, loaded: 100))
        XCTAssertNil(RoomBrowse.nextPageMarker(requested: 100, received: 0, last: "r1", previous: nil, total: nil, loaded: 0))
        XCTAssertNil(RoomBrowse.nextPageMarker(requested: 100, received: 100, last: "r1", previous: "r1", total: nil, loaded: 200))
        XCTAssertNil(
            RoomBrowse.nextPageMarker(
                requested: 100, received: 100, last: "r1", previous: nil, total: nil, loaded: RoomBrowse.maxRooms))
    }
}
