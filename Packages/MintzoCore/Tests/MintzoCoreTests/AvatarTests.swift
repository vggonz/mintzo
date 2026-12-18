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
