import XCTest

@testable import MintzaCore

final class MessageTextTests: XCTestCase {
    func testActionMessageIsRecognisedOnlyWithTheExactPrefix() {
        XCTAssertEqual(MessageText.action(in: "/me waves"), "waves")
        XCTAssertEqual(MessageText.action(in: "/me   waves  "), "waves")
        XCTAssertNil(MessageText.action(in: "/me"))
        XCTAssertNil(MessageText.action(in: "/me "))
        XCTAssertNil(MessageText.action(in: "/meow"))
        XCTAssertNil(MessageText.action(in: "hello /me waves"))
        XCTAssertNil(MessageText.action(in: "/ME waves"))
    }

    private func addresses(_ text: String) -> [String] { MessageText.links(in: text).map { String(text[$0.range]) } }

    func testWebAddressesAreFoundWithoutTheirSurroundingPunctuation() {
        XCTAssertEqual(addresses("see https://example.org/a?b=1."), ["https://example.org/a?b=1"])
        XCTAssertEqual(addresses("(http://example.org/path)"), ["http://example.org/path"])
        XCTAssertEqual(addresses("<https://example.org>, and www.example.com!"), ["https://example.org", "www.example.com"])
        XCTAssertEqual(addresses("https://example.org/wiki/Mint_(plant)"), ["https://example.org/wiki/Mint_(plant)"])
        XCTAssertEqual(addresses("a\nhttps://one.example\nhttps://two.example"), ["https://one.example", "https://two.example"])
    }

    func testAnAddressWithoutAWebSchemeIsNotALink() {
        XCTAssertTrue(addresses("javascript:alert(1) file:///etc/passwd tel:123 mailto:a@b.org xmpp:a@b.org").isEmpty)
        XCTAssertTrue(addresses("example.org and https:// and http://nodot and wwwfoo.bar").isEmpty)
        XCTAssertTrue(addresses("").isEmpty)
    }

    func testAddressWithoutSchemeGetsHttps() {
        let links = MessageText.links(in: "go to WWW.Example.com/x")
        XCTAssertEqual(links.map(\.url.absoluteString), ["https://WWW.Example.com/x"])
    }

    func testHostileLongWordsAreRejectedQuickly() {
        let started = Date()
        XCTAssertTrue(MessageText.links(in: String(repeating: ")", count: 200_000)).isEmpty)
        XCTAssertTrue(MessageText.links(in: "https://example.org/" + String(repeating: "a", count: 5_000)).isEmpty)
        XCTAssertEqual(addresses("https://example.org/a" + String(repeating: ")", count: 500)), ["https://example.org/a"])
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }
}
