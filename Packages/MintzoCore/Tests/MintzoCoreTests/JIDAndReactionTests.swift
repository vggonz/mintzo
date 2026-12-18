import XCTest
@testable import MintzoCore

final class JIDTests: XCTestCase {
    func testParsesFullJID() throws {
        let jid = try XCTUnwrap(JID("Alice@Example.ORG/Phone"))
        XCTAssertEqual(jid.local, "alice")
        XCTAssertEqual(jid.domain, "example.org")
        XCTAssertEqual(jid.resource, "Phone")
        XCTAssertEqual(jid.bareString, "alice@example.org")
        XCTAssertEqual(jid.description, "alice@example.org/Phone")
        XCTAssertEqual(jid.bare.resource, nil)
    }

    func testParsesDomainOnlyAndResourceWithSlashes() throws {
        XCTAssertEqual(JID("example.org")?.local, nil)
        XCTAssertEqual(JID("room@muc.example.org/nick/with/slash")?.resource, "nick/with/slash")
    }

    func testRejectsInvalid() {
        XCTAssertNil(JID(""))
        XCTAssertNil(JID("@example.org"))
        XCTAssertNil(JID("user@"))
        XCTAssertNil(JID("a@b@c"))
        XCTAssertNil(JID("user@example.org/"))
        XCTAssertNil(JID(String(repeating: "a", count: 1024) + "@example.org"))
    }
}

final class ReactionRulesTests: XCTestCase {
    func testValidEmojis() {
        for emoji in ["👍", "❤️", "😂", "🇪🇸", "👨‍👩‍👧", "👍🏽"] {
            XCTAssertTrue(ReactionRules.isValidEmoji(emoji), emoji)
        }
    }

    func testInvalidEmojis() {
        for value in ["", "a", "1", "#", "*", "👍👍", "hello", " "] {
            XCTAssertFalse(ReactionRules.isValidEmoji(value), value)
        }
    }

    func testNormalizeDropsInvalidAndDuplicatesKeepingOrder() {
        XCTAssertEqual(ReactionRules.normalize(["👍", "x", "👍", "❤️"]), ["👍", "❤️"])
    }

    func testNormalizeCapsCount() {
        let many = (0..<40).map { String(UnicodeScalar(0x1F600 + $0)!) }
        XCTAssertEqual(ReactionRules.normalize(many).count, ReactionRules.maxEmojisPerSender)
    }

    func testAggregateOrdersByCountThenAge() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let records = [
            ReactionRecord(messageId: 1, senderKey: "a", emoji: "👍", reactedAt: t0),
            ReactionRecord(messageId: 1, senderKey: "b", emoji: "👍", reactedAt: t0 + 5),
            ReactionRecord(messageId: 1, senderKey: "me", emoji: "❤️", reactedAt: t0 + 1),
            ReactionRecord(messageId: 1, senderKey: "c", emoji: "😂", reactedAt: t0 + 2),
        ]
        let summary = ReactionSummary.aggregate(records, myKey: "me")
        XCTAssertEqual(summary.map(\.emoji), ["👍", "❤️", "😂"])
        XCTAssertEqual(summary.map(\.count), [2, 1, 1])
        XCTAssertEqual(summary.map(\.reactedByMe), [false, true, false])
    }
}
