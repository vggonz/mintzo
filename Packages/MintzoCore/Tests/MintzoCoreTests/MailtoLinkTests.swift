import XCTest

@testable import MintzoCore

final class MailtoLinkTests: XCTestCase {
    func testAnAddressBecomesAMailtoUrl() throws {
        let link = try XCTUnwrap(MailtoLink.parse("mailto:John.Doe+news@Example.COM"))
        XCTAssertEqual(link.address, "John.Doe+news@example.com")
        XCTAssertEqual(link.url.absoluteString, "mailto:John.Doe+news@example.com")
        XCTAssertEqual(MailtoLink.parse("  MAILTO:a@b.org\n")?.address, "a@b.org")
        XCTAssertEqual(MailtoLink.parse("mailto:a%40b.org")?.address, "a@b.org")
    }

    func testOnlyTheAddressSurvivesIntoTheUrl() throws {
        let link = try XCTUnwrap(MailtoLink.parse("mailto:a@b.org?subject=Hi&bcc=eve@evil.example&body=x#frag"))
        XCTAssertEqual(link.url.absoluteString, "mailto:a@b.org")
    }

    func testThingsThatAreNotOneAddressAreRejected() {
        for text in [
            "", "mailto:", "mailto:?subject=x", "mailto:a", "mailto:@b.org", "mailto:a@", "mailto:a@b", "mailto:a@b.",
            "mailto:a@.b.org", "mailto:a@b..org", "mailto:a@-b.org", "mailto:a@b-.org", "mailto:a@1.2", "mailto:a b@c.org",
            "mailto:a@b@c.org", "mailto:a@b.org,c@d.org", "mailto:.a@b.org", "mailto:a.@b.org", "mailto:a..b@c.org",
            "mailto:a'b@c.org", "mailto:a<b>@c.org", "mailto:a@exämple.org", "mailto:ä@example.org", "mailto://a@b.org",
            "mailto:a@b.org\u{200B}", "mailto:%00a@b.org", "mailto:a@b_c.org", "xmpp:a@b.org", "https://b.org",
            "mailto:" + String(repeating: "a", count: 65) + "@b.org",
            "mailto:a@" + String(repeating: "b", count: 64) + ".org",
        ] {
            XCTAssertNil(MailtoLink.parse(text), text)
        }
        XCTAssertNotNil(MailtoLink.parse("mailto:" + String(repeating: "a", count: 64) + "@b.org"))
        XCTAssertNotNil(MailtoLink.parse("mailto:a@xn--p1ai.xn--80asehdb"))
    }

    func testAFailureNamesTheStepThatGaveUp() {
        XCTAssertNil(MailtoLink.failure(of: "mailto:a@b.org"))
        XCTAssertEqual(MailtoLink.failure(of: "xmpp:a@b.org"), .noScheme)
        XCTAssertEqual(MailtoLink.failure(of: "mailto:"), .noAddress)
        XCTAssertEqual(MailtoLink.failure(of: "mailto:%zz@b.org"), .badEscape)
        XCTAssertEqual(MailtoLink.failure(of: "mailto:a b@c.org"), .badUser)
        XCTAssertEqual(MailtoLink.failure(of: "mailto:a@b_c.org"), .badDomain)
        XCTAssertEqual(MailtoLink.failure(of: "mailto:a@b"), .badDomain)
        XCTAssertEqual(MailtoLink.failure(of: "mailto:" + String(repeating: "a", count: 3000)), .tooLong)
    }
}
