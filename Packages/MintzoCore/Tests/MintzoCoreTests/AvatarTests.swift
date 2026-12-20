import XCTest
@testable import MintzoCore

final class AvatarHashTests: XCTestCase {
    func testOnlyLowercaseSha1HexIsAccepted() {
        XCTAssertTrue(AvatarHash.isValid("a94a8fe5ccb19ba61c4c0873d391e987982fbbd3"))
        XCTAssertFalse(AvatarHash.isValid("A94A8FE5CCB19BA61C4C0873D391E987982FBBD3"))
        XCTAssertFalse(AvatarHash.isValid("a94a8fe5ccb19ba61c4c0873d391e987982fbbd"))
        XCTAssertFalse(AvatarHash.isValid("../../a94a8fe5ccb19ba61c4c0873d391e987982"))
        XCTAssertFalse(AvatarHash.isValid(""))
    }
}

final class RoomAvatarTests: XCTestCase {
    private let first = String(repeating: "a", count: 40)
    private let second = String(repeating: "b", count: 40)

    func testAdvertisedHashesAreNormalisedAndDeduplicated() {
        let values = [first.uppercased(), " \(second) ", first, "not-a-hash", ""]
        XCTAssertEqual(RoomAvatar.hashes(from: values), [first, second])
    }

    func testOnlyRasterPicturesAreDisplayable() {
        XCTAssertTrue(RoomAvatar.isDisplayable(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
        XCTAssertTrue(RoomAvatar.isDisplayable(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])))
        XCTAssertTrue(RoomAvatar.isDisplayable(Data("GIF89a".utf8)))
        XCTAssertTrue(RoomAvatar.isDisplayable(Data("RIFF\u{1}\u{2}\u{3}\u{4}WEBPVP8 ".utf8)))
        XCTAssertFalse(RoomAvatar.isDisplayable(Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)))
        XCTAssertFalse(RoomAvatar.isDisplayable(Data("RIFF\u{1}\u{2}\u{3}\u{4}WAVEfmt ".utf8)))
        XCTAssertFalse(RoomAvatar.isDisplayable(Data()))
    }

    func testThePictureTheRoomAdvertisesIsChosenInItsOrder() {
        let candidates = [(hash: first, picture: "one"), (hash: second, picture: "two")]
        XCTAssertEqual(RoomAvatar.select(from: candidates, advertised: [second, first])?.picture, "two")
        XCTAssertNil(RoomAvatar.select(from: candidates, advertised: [String(repeating: "c", count: 40)]))
        XCTAssertNil(RoomAvatar.select(from: candidates, advertised: []))
    }
}

final class AvatarStoreTests: XCTestCase {
    private var store: ChatStore!
    private var accountId: Int64!
    private let first = String(repeating: "a", count: 40)
    private let second = String(repeating: "b", count: 40)

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        accountId = try await store.upsertAccount(jid: "me@example.org").id!
    }

    func testSettingReturnsThePreviousPicture() async throws {
        let none = try await store.setAvatar(accountId: accountId, jid: "alice@example.org", hash: first)
        XCTAssertNil(none)
        let replaced = try await store.setAvatar(accountId: accountId, jid: "alice@example.org", hash: second)
        XCTAssertEqual(replaced, first)
        let records = try await store.avatars(accountId: accountId)
        XCTAssertEqual(records.map(\.hash), [second])
    }

    func testAPictureIsInUseWhileAnyoneStillHasIt() async throws {
        try await store.setAvatar(accountId: accountId, jid: "alice@example.org", hash: first)
        try await store.setAvatar(accountId: accountId, jid: "bob@example.org", hash: first)
        let removed = try await store.removeAvatar(accountId: accountId, jid: "alice@example.org")
        XCTAssertEqual(removed, first)
        let stillShared = try await store.isAvatarInUse(hash: first)
        XCTAssertTrue(stillShared)
        try await store.removeAvatar(accountId: accountId, jid: "bob@example.org")
        let unused = try await store.isAvatarInUse(hash: first)
        XCTAssertFalse(unused)
    }

    func testPicturesAreRemovedWithTheAccount() async throws {
        try await store.setAvatar(accountId: accountId, jid: "alice@example.org", hash: first)
        try await store.removeAccount(id: accountId)
        let inUse = try await store.isAvatarInUse(hash: first)
        XCTAssertFalse(inUse)
    }
}
