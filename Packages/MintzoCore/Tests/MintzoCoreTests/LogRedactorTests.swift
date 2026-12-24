import XCTest

@testable import MintzoCore

final class LogRedactorTests: XCTestCase {
    private func redact(_ text: String) -> String { LogRedactor.redact(text) }

    // MARK: Kept as it is

    func testTextWithNothingToRedactIsUnchanged() {
        let lines = [
            "",
            "connected",
            "2026-12-24 13:51:03.292 connected, port 5222, 3 messages, version 1.2.3 (build 45) at 12:30:45",
            "2026-12-24T13:51:03.292Z sync finished in 1.5s, 0.25MB, 3.14 per cent",
            "iOS 26.1, Mintzo v1.0-beta, e.g. a thing, i.e. another",
            "error: XMPPError.remote_server_timeout after 20 s",
            "failed: OMEMOSendFailure.untrusted, GRDB.DatabaseError, NSURLErrorDomain -1009, URLError.timedOut",
            "see log.txt, Library/Caches/photo.png and /var/mobile/Containers/Shared/AppGroup/data.sqlite",
            "devices [123,456] mac aa:bb:cc:dd:ee:ff ratio 1:2:3",
            "@alice mentioned someone@ and @ alone",
            "- - -- ... :: // \\ ! ? #1 (2) [3] {4}",
        ]
        for line in lines {
            XCTAssertEqual(redact(line), line)
        }
    }

    func testLineBreaksAndSpacingAreKept() {
        XCTAssertEqual(
            redact("a  alice@example.org\r\n\tb bob@example.org\n\nc alice@example.org"),
            "a  <jid-1>\r\n\tb <jid-2>\n\nc <jid-1>")
    }

    // MARK: Addresses

    func testFullAndBareJIDsShareTheirAddressPlaceholder() {
        XCTAssertEqual(
            redact("from alice@example.org/Phone to bob@example.org, carbon of alice@example.org"),
            "from <jid-1>/<res-1> to <jid-2>, carbon of <jid-1>")
        XCTAssertEqual(
            redact("alice@example.org/Phone alice@example.org/Tablet Alice@Example.ORG/Phone"),
            "<jid-1>/<res-1> <jid-1>/<res-2> <jid-1>/<res-1>")
    }

    func testMucRoomAndOccupantAddresses() {
        XCTAssertEqual(
            redact("joined room@conference.example.org as room@conference.example.org/Some Nick"),
            "joined <jid-1> as <jid-1>/<res-1> Nick")
        XCTAssertEqual(redact("presence from room@conference.example.org/nick/with/slashes"), "presence from <jid-1>/<res-1>")
    }

    func testResourcesWithDotsAndPunctuation() {
        XCTAssertEqual(
            redact("bound to alice@example.org/Mintzo.x7Kq, next"),
            "bound to <jid-1>/<res-1>, next")
        XCTAssertEqual(redact("alice@example.org/"), "<jid-1>/")
    }

    func testDomainOnlyAddressesAndResources() {
        XCTAssertEqual(redact("server example.org answered"), "server <host-1> answered")
        XCTAssertEqual(redact("pep example.org/Gateway done"), "pep <host-1>/<res-1> done")
    }

    func testEmailLikeTokens() {
        XCTAssertEqual(
            redact("write to john.doe+tag@mail.example.com, or jane_roe@example.net; thanks"),
            "write to <jid-1>, or <jid-2>; thanks")
        XCTAssertEqual(redact("mailto:john@example.com?subject=hi"), "mailto:<url-1>")
        XCTAssertEqual(redact("local user@localhost and user@192.0.2.7"), "local <jid-1> and <jid-2>")
    }

    func testUnicodeAddresses() {
        XCTAssertEqual(redact("from ünï@ex-ämple.org/📱 phone ok"), "from <jid-1>/<res-1> phone ok")
        XCTAssertEqual(redact("alice@example.org/Mintzo-📱x ok"), "<jid-1>/<res-1> ok")
        XCTAssertEqual(redact("host bücher.example and 例え.テスト"), "host <host-1> and <host-2>")
        XCTAssertEqual(redact("punycode xn--bcher-kva.example done"), "punycode <host-1> done")
        XCTAssertEqual(redact("nur straße.de…"), "nur <host-1>…")
    }

    func testUnderscoresAndCaseInHostNames() {
        XCTAssertEqual(redact("srv _xmpp-client._tcp.example.org ok"), "srv <host-1> ok")
        XCTAssertEqual(redact("typed Chat.Example.Org and chat.example.org and CHAT.EXAMPLE.ORG"), "typed <host-1> and <host-1> and <host-1>")
    }

    // MARK: Hosts and ports

    func testHostsKeepTheirPort() {
        XCTAssertEqual(redact("connecting to chat.example.org:5223"), "connecting to <host-1>:5223")
        XCTAssertEqual(redact("tried chat.example.org:5222 then chat.example.org:443, then xmpp.example.net:5222"),
            "tried <host-1>:5222 then <host-1>:443, then <host-2>:5222")
        XCTAssertEqual(redact("alice@example.org:5222"), "<jid-1>:5222")
        XCTAssertEqual(redact("chat.example.org:5223/xmpp"), "<host-1>:5223/<res-1>")
    }

    func testPunctuationAroundAddressesIsKept() {
        XCTAssertEqual(redact("sent to jid@example.org."), "sent to <jid-1>.")
        XCTAssertEqual(redact("(host.example.org)"), "(<host-1>)")
        XCTAssertEqual(redact("resolve host.example.org: no answer"), "resolve <host-1>: no answer")
        XCTAssertEqual(redact("[host.example.org], <alice@example.org>, \"bob@example.org\", 'chat.example.org'"),
            "[<host-1>], <<jid-1>>, \"<jid-2>\", '<host-2>'")
        XCTAssertEqual(redact("host=chat.example.org;user=alice@example.org"), "host=<host-1>;user=<jid-1>")
        XCTAssertEqual(redact("{\"jid\":\"alice@example.org\",\"host\":\"chat.example.org\"}"), "{\"jid\":\"<jid-1>\",\"host\":\"<host-1>\"}")
        XCTAssertEqual(redact("Failed:chat.example.org..."), "Failed:<host-1>...")
        XCTAssertEqual(redact("alice@example.org's phone"), "<jid-1>'s phone")
        XCTAssertEqual(redact(".example.org and chat.example.org?x"), ".<host-1> and <host-2>?x")
    }

    func testPathsKeepTheirShapeButNotTheirHosts() {
        XCTAssertEqual(
            redact("/var/mobile/Containers/Shared/AppGroup/chat.example.org/log.txt"),
            "/var/mobile/Containers/Shared/AppGroup/<host-1>/log.txt")
        XCTAssertEqual(redact("cache/alice@example.org/avatar.png"), "cache/<jid-1>/avatar.png")
    }

    // MARK: IP addresses

    func testIPv4() {
        XCTAssertEqual(redact("from 192.0.2.10:5222 via 192.0.2.10, then 198.51.100.7."), "from <ip-1>:5222 via <ip-1>, then <ip-2>.")
        XCTAssertEqual(redact("net 10.0.0.0/8 and (127.0.0.1)"), "net <ip-1>/8 and (<ip-2>)")
        XCTAssertEqual(redact("odd 999.1.1.1 too"), "odd <ip-1> too")
    }

    func testIPv6() {
        XCTAssertEqual(redact("loopback ::1 and 2001:db8::1."), "loopback <ip-1> and <ip-2>.")
        XCTAssertEqual(redact("link fe80::1%en0, full 2001:0db8:0000:0000:0000:ff00:0042:8329"), "link <ip-1>, full <ip-2>")
        XCTAssertEqual(redact("mapped ::ffff:192.0.2.1 and 64:ff9b::192.0.2.33"), "mapped <ip-1> and <ip-2>")
        XCTAssertEqual(redact("net 2001:db8::/32"), "net <ip-1>/32")
        XCTAssertEqual(redact("addr [::1]:5222 and [2001:db8::ff]:5223 and [fe80::1%25en0]"), "addr [<ip-1>]:5222 and [<ip-2>]:5223 and [<ip-3>]")
        XCTAssertEqual(redact("IPv6 2001:DB8::A equals 2001:db8::a"), "IPv6 <ip-1> equals <ip-1>")
    }

    func testTimesAndOtherColonGroupsAreNotAddresses() {
        for text in ["12:30:45", "at 01:02:03.456 now", "1:2:3:4:5:6:7", "a:b:c:d", "12:30", ":::", "1::2::3", "2001:db8:::1", "12345::1"] {
            let redacted = redact(text)
            XCTAssertFalse(redacted.contains("<ip-"), "\(text) -> \(redacted)")
        }
        XCTAssertEqual(redact("at 12:30:45 and 01:02:03.456"), "at 12:30:45 and 01:02:03.456")
    }

    // MARK: URLs

    func testURLsLoseHostPathAndQuery() {
        XCTAssertEqual(redact("open https://example.org/path/to?token=abc123&x=1#frag now"), "open https://<url-1> now")
        XCTAssertEqual(redact("link xmpp:room@conference.example.org?join;password=secret failed"), "link xmpp:<url-1> failed")
        XCTAssertEqual(redact("link XMPP:alice@example.org?message;body=hi"), "link XMPP:<url-1>")
        XCTAssertEqual(
            redact("a https://example.org/a b https://example.org/b c https://example.org/a"),
            "a https://<url-1> b https://<url-2> c https://<url-1>")
        XCTAssertEqual(redact("upload to https://[2001:db8::1]:5443/up/slot/file.jpg ok"), "upload to https://<url-1> ok")
        XCTAssertEqual(redact("download aesgcm://files.example.org/f/x#0123abcd"), "download aesgcm://<url-1>")
    }

    func testURLsInPunctuationAndStructures() {
        XCTAssertEqual(redact("(see https://example.org/x)."), "(see https://<url-1>).")
        XCTAssertEqual(redact("'https://example.org/x', next"), "'https://<url-1>', next")
        XCTAssertEqual(redact("{\"url\":\"https://example.org/x?y=1\"}"), "{\"url\":\"https://<url-1>\"}")
        XCTAssertEqual(redact("url:https://example.org/x"), "url:https://<url-1>")
        XCTAssertEqual(redact("[https://example.org/a_(b)]"), "[https://<url-1>]")
        XCTAssertEqual(redact("geo:41.38,2.17 and tel:+34600111222"), "geo:<url-1> and tel:<url-2>")
        XCTAssertEqual(redact("wrote xmpp: and https:// without a body"), "wrote xmpp: and https:// without a body")
    }

    // MARK: Placeholders

    func testPlaceholdersAreNumberedPerKindInOrderOfAppearance() {
        let redacted = redact("a@b.org c.example.org 192.0.2.1 https://x.example.org/y d@e.org f.example.org 192.0.2.2 g.example.org")
        XCTAssertEqual(redacted, "<jid-1> <host-1> <ip-1> https://<url-1> <jid-2> <host-2> <ip-2> <host-3>")
    }

    func testEachCallStartsAgain() {
        XCTAssertEqual(redact("alice@example.org"), "<jid-1>")
        XCTAssertEqual(redact("bob@example.org"), "<jid-1>")
        XCTAssertEqual(redact("alice@example.org bob@example.org"), "<jid-1> <jid-2>")
    }

    func testRedactingTwiceChangesNothing() {
        let text = """
            2026-12-24 13:51:03.292 connecting to chat.example.org:5223 (192.0.2.10, [2001:db8::1]:5223, ::1)
            as alice@example.org/Phone; room room@conference.example.org/Nick, mail john@example.com.
            link xmpp:room@conference.example.org?join and https://example.org/a?b=c, host (example.net).
            nothing here: 12:30:45, 1.2.3, port 5222, XMPPError.item_not_found
            """
        let once = redact(text)
        XCTAssertNotEqual(once, text)
        XCTAssertEqual(redact(once), once)
    }

    func testNothingRecognizableSurvives() {
        let text = """
            host chat.example.org, jid alice@example.org/Phone, room team@conference.example.org/Bob,
            ipv4 192.0.2.44, ipv6 2001:db8:abcd::17 [fe80::2]:5222, url https://example.org/secret?token=1,
            xmpp:carol@example.org?join, mail dave@mail.example.net, host example.net:5223.
            """
        let redacted = redact(text)
        for secret in [
            "example", "alice", "Phone", "team", "Bob", "192", "2001", "abcd", "fe80", "secret", "token", "carol", "dave", "mail.",
        ] {
            XCTAssertFalse(redacted.contains(secret), "\(secret) leaked: \(redacted)")
        }
        XCTAssertTrue(redacted.contains(":5223"))
        XCTAssertTrue(redacted.contains(":5222"))
    }

    // MARK: The connection log as the app writes it

    func testLinesOfTheConnectionLogLoseTheirAddresses() {
        let log = """
            Mintzo connection log for alice@example.org
            12:30:45 Connecting to example.org
            12:30:46 Push registration with push.example.org failed: timed out after 20 s
            12:30:47 Disconnected: network lost (3 s after the attempt started)
            """
        let redacted = redact(log)
        for secret in ["alice", "example.org", "push."] {
            XCTAssertFalse(redacted.contains(secret), "\(secret) survived in: \(redacted)")
        }
        XCTAssertTrue(redacted.contains("12:30:47 Disconnected: network lost (3 s after the attempt started)"))
        XCTAssertTrue(redacted.contains("timed out after 20 s"))
    }

    // MARK: Odd input

    func testOddInputDoesNotTrap() {
        let long = String(repeating: "a", count: 5000)
        XCTAssertEqual(redact(long), long)
        XCTAssertEqual(redact(long + "@" + long + ".org"), "<jid-1>")
        XCTAssertEqual(redact("a." + long), "a." + long, "no top-level domain is that long")
        XCTAssertEqual(redact(String(repeating: ".", count: 100)), String(repeating: ".", count: 100))
        XCTAssertEqual(redact(String(repeating: ":", count: 100)), String(repeating: ":", count: 100))
        XCTAssertEqual(redact(String(repeating: "<", count: 50) + String(repeating: "[", count: 50)), String(repeating: "<", count: 50) + String(repeating: "[", count: 50))
        for text in ["<", "<jid", "<jid-", "<jid-1", "<jid-x>", "<>", "[", "[]", "[::1", "https://", "xmpp:", "@", "a@", "@b", "/", "//", "a/", "/a", ":", "%", "[%]", "\u{0}", "😀", "e\u{301}.org"] {
            _ = redact(text)
        }
        XCTAssertEqual(redact("<jid-x> <host-> <foo-1>"), "<jid-x> <host-> <foo-1>")
    }
}
