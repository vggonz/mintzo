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

    func testOddInputsNeverCrash() {
        for input in ["@", "/", "@/", "@@", "//", "a@/b", "/@a", "@a/b", "a@b/", " / ", "\u{0}", "a@b/c@d/e", "@/@"] {
            if let jid = JID(input) {
                XCTAssertEqual(jid.bare.resource, nil, input)
                XCTAssertEqual(jid.bare.domain, jid.domain, input)
            }
        }
        XCTAssertNil(JID("@"))
        XCTAssertNil(JID("/"))
        XCTAssertNil(JID("@/"))
        XCTAssertNil(JID("a@/b"))
        XCTAssertNil(JID("/a@b"))
        XCTAssertNil(JID("@a/b"))
    }

    func testBareOfValidJIDsIsUnchanged() throws {
        let full = try XCTUnwrap(JID("Alice@Example.ORG/Phone/1"))
        XCTAssertEqual(full.bare, JID("alice@example.org"))
        XCTAssertTrue(full.bare.isBare)
        XCTAssertEqual(full.bare.description, "alice@example.org")
        let bare = try XCTUnwrap(JID("alice@example.org"))
        XCTAssertEqual(bare.bare, bare)
        let domainOnly = try XCTUnwrap(JID("example.org/res"))
        XCTAssertEqual(domainOnly.bare, JID("example.org"))
        XCTAssertEqual(domainOnly.bare.local, nil)
    }

    func testBareOfLongAndUnicodeJIDs() throws {
        let longLocal = String(repeating: "a", count: 1023)
        let longJID = try XCTUnwrap(JID("\(longLocal)@example.org/\(String(repeating: "r", count: 1023))"))
        XCTAssertEqual(longJID.bare.local, longLocal)
        XCTAssertNil(longJID.bare.resource)

        let unicode = try XCTUnwrap(JID("Ünï@Ex-ämple.ORG/📱 phone"))
        XCTAssertEqual(unicode.bare.bareString, "ünï@ex-ämple.org")
        XCTAssertEqual(unicode.bare.resource, nil)
        XCTAssertEqual(unicode.with(resource: "💻")?.description, "ünï@ex-ämple.org/💻")
    }

    func testBareSurvivesLowercasingThatGrowsPastTheLengthLimit() throws {
        // "İ" is 2 bytes; its lowercase form is 3 bytes, so 400 of them pass validation but grow to 1200 bytes.
        let local = String(repeating: "\u{130}", count: 400)
        XCTAssertLessThanOrEqual(local.utf8.count, 1023)
        let jid = try XCTUnwrap(JID("\(local)@example.org/phone"))
        XCTAssertGreaterThan(jid.local?.utf8.count ?? 0, 1023)
        let bare = jid.bare
        XCTAssertEqual(bare.local, jid.local)
        XCTAssertEqual(bare.domain, "example.org")
        XCTAssertNil(bare.resource)
        XCTAssertEqual(bare.bare, bare)
        XCTAssertEqual(jid.with(resource: "tablet")?.resource, "tablet")
        XCTAssertNil(jid.with(resource: String(repeating: "r", count: 1024)))
        XCTAssertNil(jid.with(resource: nil)?.resource)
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
