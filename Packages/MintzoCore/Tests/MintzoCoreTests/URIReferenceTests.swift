import XCTest

@testable import MintzoCore

final class URIReferenceTests: XCTestCase {
    private func read(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws -> URIReference {
        try XCTUnwrap(URIReference(parsing: text), text, file: file, line: line)
    }

    // MARK: The reading of RFC 3986

    func testAnAuthorityFormIsSplitIntoItsParts() throws {
        let uri = try read("foo://user:pw@host:8042/over/there?name=ferret#nose")
        XCTAssertEqual(uri.scheme, "foo")
        XCTAssertEqual(uri.authority, "user:pw@host:8042")
        XCTAssertEqual(uri.path, "/over/there")
        XCTAssertEqual(uri.query, "name=ferret")
        XCTAssertEqual(uri.fragment, "nose")
    }

    func testASchemeAndAPathHaveNoAuthority() throws {
        let xmpp = try read("xmpp:discuss@conference.soprani.ca?join")
        XCTAssertEqual(xmpp.scheme, "xmpp")
        XCTAssertNil(xmpp.authority)
        XCTAssertEqual(xmpp.path, "discuss@conference.soprani.ca")
        XCTAssertEqual(xmpp.query, "join")
        XCTAssertNil(xmpp.fragment)

        let mail = try read("mailto:John.Doe@example.com")
        XCTAssertEqual(mail.scheme, "mailto")
        XCTAssertNil(mail.authority)
        XCTAssertEqual(mail.path, "John.Doe@example.com")

        let urn = try read("urn:oasis:names:specification:docbook:dtd:xml:4.1.2")
        XCTAssertEqual(urn.scheme, "urn")
        XCTAssertEqual(urn.path, "oasis:names:specification:docbook:dtd:xml:4.1.2")
    }

    func testTheSchemeIsLowerCasedAndTheRestKeepsItsCase() throws {
        let uri = try read("XMPP:Room@Example.ORG")
        XCTAssertEqual(uri.scheme, "xmpp")
        XCTAssertEqual(uri.path, "Room@Example.ORG")
    }

    func testTheFirstQuestionMarkAndNumberSignDecideWhereThePartsEnd() throws {
        let uri = try read("xmpp:a@b.org?join;password=x?y#frag?ment#more")
        XCTAssertEqual(uri.path, "a@b.org")
        XCTAssertEqual(uri.query, "join;password=x?y")
        XCTAssertEqual(uri.fragment, "frag?ment#more")
        XCTAssertNil(try read("xmpp:a@b.org#frag?x").query)
        XCTAssertEqual(try read("xmpp:a@b.org?").query, "")
        XCTAssertEqual(try read("xmpp:").path, "")
    }

    func testAnAuthorityStopsAtTheFirstSlashQuestionMarkOrNumberSign() throws {
        XCTAssertEqual(try read("xmpp://a@b.org/room@host").authority, "a@b.org")
        XCTAssertEqual(try read("xmpp://a@b.org/room@host").path, "/room@host")
        XCTAssertEqual(try read("xmpp://room@b.org?join").authority, "room@b.org")
        XCTAssertEqual(try read("xmpp://room@b.org?join").path, "")
        XCTAssertEqual(try read("xmpp://room@b.org#x").authority, "room@b.org")
        XCTAssertEqual(try read("xmpp:///").authority, "")
    }

    func testWhatIsNotAnAbsoluteUriIsNotRead() {
        for text in ["", "a/b:c", "?a:b", "#a:b", "1http:x", ":x", "-a:b", "a b:c", "a_b:c", "https", "romeo@example.net", "é:x"] {
            XCTAssertNil(URIReference(parsing: text), text)
        }
    }

    func testSchemeCharactersAreLettersDigitsPlusMinusAndDot() throws {
        XCTAssertEqual(try read("a+b-c.d1:x").scheme, "a+b-c.d1")
        XCTAssertEqual(try read("x:").scheme, "x")
    }

    func testTheInputIsBounded() {
        XCTAssertNotNil(URIReference(parsing: "xmpp:" + String(repeating: "a", count: URIReference.maxLength - 5)))
        XCTAssertNil(URIReference(parsing: "xmpp:" + String(repeating: "a", count: URIReference.maxLength)))
    }

    // MARK: Percent encoding

    func testPercentEscapesAreDecodedAsUTF8() {
        XCTAssertEqual(PercentEncoding.decode("friar%40example.org"), "friar@example.org")
        XCTAssertEqual(PercentEncoding.decode("caf%C3%A9"), "café")
        XCTAssertEqual(PercentEncoding.decode("%f0%9F%99%82"), "🙂")
        XCTAssertEqual(PercentEncoding.decode("plain text, no escapes ñ"), "plain text, no escapes ñ")
        XCTAssertEqual(PercentEncoding.decode(""), "")
    }

    func testAMalformedEscapeOrBrokenUTF8ReadsNothing() {
        for text in ["%", "%4", "%zz", "%%%", "a%2", "%C3", "%C3%28", "%FF", "%00", "a%00b"] {
            XCTAssertNil(PercentEncoding.decode(text), text)
        }
    }

    // MARK: Characters

    func testTheKindsOfCharactersAnAddressTellApart() {
        for scalar in ["a", "Z", "0", "-", ".", "_", "+", "~", "="] as [Unicode.Scalar] {
            XCTAssertFalse(LinkText.isForbiddenInUser(scalar), String(scalar))
        }
        for scalar in ["\"", "&", "'", "/", ":", "<", ">", "@", " ", "\t", "\n", "\u{0}", "\u{7F}", "\u{200B}", "\u{A0}", "\u{AD}", "\u{2028}"]
            as [Unicode.Scalar]
        {
            XCTAssertTrue(LinkText.isForbiddenInUser(scalar), "U+\(String(scalar.value, radix: 16))")
        }
        for scalar in ["a", "9", "-", ".", "_", "ü", "я", "中", "\u{308}"] as [Unicode.Scalar] {
            XCTAssertTrue(LinkText.isDomainCharacter(scalar), String(scalar))
        }
        for scalar in ["!", " ", ":", "/", "@", "%", "\u{FFFC}", "\u{200B}", "🙂"] as [Unicode.Scalar] {
            XCTAssertFalse(LinkText.isDomainCharacter(scalar), "U+\(String(scalar.value, radix: 16))")
        }
    }

    func testTrimmingTakesBlanksOutOfBothEndsOnly() {
        XCTAssertEqual(LinkText.trimmed("  \n xmpp:a b@c.org \t\u{A0}"), "xmpp:a b@c.org")
        XCTAssertEqual(LinkText.trimmed(" \n "), "")
        XCTAssertEqual(LinkText.trimmed("abc"), "abc")
    }
}
