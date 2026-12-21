import XCTest

@testable import MintzoCore

final class DeviceContactsTests: XCTestCase {
    func testJabberAddressesAreFoundWhateverTheCaseOfTheServiceName() {
        let jids = DeviceContactAddresses.jids(
            instantMessages: [("Jabber", "Romeo@Example.NET"), ("XMPP", "juliet@example.net"), ("Skype", "live:romeo")],
            urls: [])
        XCTAssertEqual(jids, ["romeo@example.net", "juliet@example.net"])
    }

    func testXmppLinksAreReadAndOtherLinksAreIgnored() {
        let jids = DeviceContactAddresses.jids(
            instantMessages: [],
            urls: [
                "xmpp:romeo@example.net?message;body=Hi", "XMPP:juliet@example.net#fragment",
                "xmpp:friar%40example.org", "https://example.net/romeo", "xmpp://me@example.com/nurse@example.net",
            ])
        XCTAssertEqual(jids, ["romeo@example.net", "juliet@example.net", "friar@example.org", "nurse@example.net"])
    }

    func testAnAddressIsOnlyKeptOnce() {
        let jids = DeviceContactAddresses.jids(
            instantMessages: [("Jabber", "romeo@example.net/phone")], urls: ["xmpp:ROMEO@example.net"])
        XCTAssertEqual(jids, ["romeo@example.net"])
    }

    func testTextThatIsNotAnAddressIsSkipped() {
        for text in ["romeo", "@example.net", "romeo@localhost", "romeo@example .net", "romeo@exa<mple.net", "", "xmpp:"] {
            XCTAssertNil(DeviceContactAddresses.address(from: text), text)
        }
        XCTAssertNil(DeviceContactAddresses.address(fromLink: "xmpp://example.net"))
    }

    func testAPersonWithoutAnXmppAddressIsNotListed() {
        XCTAssertNil(DeviceContactAddresses.contact(id: "1", name: "Romeo", instantMessages: [("Skype", "romeo")], urls: []))
        let nameless = DeviceContactAddresses.contact(
            id: "2", name: "  ", instantMessages: [("Jabber", "juliet@example.net")], urls: [])
        XCTAssertEqual(nameless?.name, "juliet@example.net")
    }

    func testSuggestionsAreSortedSearchedAndLeaveOutKnownAddresses() {
        let people = [
            DeviceContact(id: "1", name: "Zoë", jids: ["zoe@example.net"]),
            DeviceContact(id: "2", name: "Álvaro", jids: ["alvaro@example.net", "alvaro@example.org"]),
            DeviceContact(id: "3", name: "Bea", jids: ["bea@example.net", "alvaro@example.net"]),
        ]
        let all = DeviceContactSuggestion.suggestions(from: people)
        XCTAssertEqual(all.map(\.jid), ["alvaro@example.net", "alvaro@example.org", "bea@example.net", "zoe@example.net"])
        XCTAssertEqual(DeviceContactSuggestion.suggestions(from: people, matching: "zoe").map(\.jid), ["zoe@example.net"])
        XCTAssertEqual(
            DeviceContactSuggestion.suggestions(from: people, matching: "alvaro").map(\.name), ["Álvaro", "Álvaro"])
        XCTAssertEqual(
            DeviceContactSuggestion.suggestions(from: people, excluding: ["alvaro@example.net"]).map(\.jid),
            ["alvaro@example.org", "bea@example.net", "zoe@example.net"])
    }
}
