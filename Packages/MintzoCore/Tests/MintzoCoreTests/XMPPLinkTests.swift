import XCTest

@testable import MintzoCore

final class XMPPLinkTests: XCTestCase {
    private let key = String(repeating: "ab", count: 32)

    // MARK: Addresses

    func testABareAddressOpensAMessage() throws {
        let link = try XCTUnwrap(XMPPLink.parse("xmpp:Romeo@Example.NET"))
        XCTAssertEqual(link.jid, "romeo@example.net")
        XCTAssertEqual(link.action, .message)
        XCTAssertNil(link.account)
        XCTAssertTrue(link.hasLocalPart)
    }

    func testTheSchemeIsCaseInsensitiveAndAFragmentIsIgnored() {
        XCTAssertEqual(XMPPLink.parse("XMPP:juliet@example.net#fragment")?.jid, "juliet@example.net")
        XCTAssertEqual(XMPPLink.parse("  xmpp:juliet@example.net\n")?.jid, "juliet@example.net")
    }

    func testPercentEncodingAndResourcesAreHandled() {
        XCTAssertEqual(XMPPLink.parse("xmpp:friar%40example.org")?.jid, "friar@example.org")
        XCTAssertEqual(XMPPLink.parse("xmpp:room@conference.example.org/nick")?.jid, "room@conference.example.org")
    }

    func testTheAccountFormNamesWhoActs() throws {
        let link = try XCTUnwrap(XMPPLink.parse("xmpp://me@example.com/nurse@example.net?message;body=Hi"))
        XCTAssertEqual(link.jid, "nurse@example.net")
        XCTAssertEqual(link.account, "me@example.com")
        XCTAssertEqual(link.action, .message)
    }

    func testADomainOnlyLinkHasNoLocalPart() throws {
        let link = try XCTUnwrap(XMPPLink.parse("xmpp:conference.xmpp.jp"))
        XCTAssertFalse(link.hasLocalPart)
        XCTAssertEqual(link.jid, "conference.xmpp.jp")
    }

    func testThingsThatAreNotAddressesAreRejected() {
        for text in [
            "", "xmpp:", "xmpp://example.net", "https://example.org", "mailto:a@b.org", "romeo@example.net",
            "xmpp:a b@example.net", "xmpp:<a>@example.net", "xmpp:a@exa mple.net", "xmpp:a@.example.net",
            "xmpp:a@example..net", "xmpp:@example.net", "xmpp:a@b@example.net",
        ] {
            XCTAssertNil(XMPPLink.parse(text), text)
        }
    }

    func testTheLinkFromAMessageJoinsItsRoom() throws {
        let link = try XCTUnwrap(XMPPLink.parse("xmpp:discuss@conference.soprani.ca?join"))
        XCTAssertEqual(link.jid, "discuss@conference.soprani.ca")
        XCTAssertEqual(link.action, .join(password: nil))
    }

    func testHabitsFromWebAddressesAreForgiven() throws {
        let room = "discuss@conference.soprani.ca"
        for text in [
            "xmpp://\(room)?join", "xmpp:\(room)/?join", "xmpp:\(room)/", "xmpp:xmpp:\(room)?join", "XMPP:XMPP:\(room)?join",
        ] {
            let link = try XCTUnwrap(XMPPLink.parse(text), text)
            XCTAssertEqual(link.jid, room, text)
        }
        XCTAssertEqual(XMPPLink.parse("xmpp://\(room)?join")?.action, .join(password: nil))
        XCTAssertEqual(XMPPLink.parse("xmpp://me@example.com/\(room)")?.account, "me@example.com")
        XCTAssertNil(XMPPLink.parse("xmpp://example.net"))
        XCTAssertNil(XMPPLink.parse("xmpp:///"))
    }

    func testAFailureNamesTheStepThatGaveUp() {
        XCTAssertNil(XMPPLink.failure(of: "xmpp:room@example.org?join"))
        XCTAssertEqual(XMPPLink.failure(of: "https://example.org"), .noScheme)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:"), .noAddress)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp://example.net"), .noAddress)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:%%%@example.org"), .badEscape)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a:b@example.org"), .forbiddenInUser)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:room@example.org:5222"), .badDomain)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:room@example..org"), .emptyDomainLabel)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:" + String(repeating: "a", count: 3000)), .tooLong)
    }

    func testTheSchemeIsNeverPartOfTheAddress() throws {
        let room = "discuss@conference.soprani.ca"
        for text in [
            "xmpp:\(room)?join", "XMPP:\(room)?join", "xmpp:xmpp:\(room)?join", "xmpp://\(room)?join", "xmpp://\(room)/?join",
            "xmpp:xmpp://\(room)?join", "xmpp:\(room)/nick?join", "xmpp:discuss%40conference.soprani.ca?join",
            "xmpp:\(room)?join#fragment", "  xmpp:\(room)?join  ",
        ] {
            let link = try XCTUnwrap(XMPPLink.parse(text), text)
            XCTAssertEqual(link.jid, room, text)
            XCTAssertEqual(link.action, .join(password: nil), text)
            XCTAssertFalse(link.jid.contains(":"), text)
            XCTAssertNil(XMPPLink.rejection(of: text), text)
        }
        XCTAssertNil(XMPPLink.parse("xmpp:discuss:xmpp:\(room)"))
    }

    func testEveryPlainCharacterIsAcceptedInAnAddress() {
        let plain = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-+~=")
        for character in plain {
            XCTAssertNotNil(XMPPLink.parse("xmpp:a\(character)b@example.org"), "user \(character)")
        }
        for character in plain where !"+~=".contains(character) {
            XCTAssertEqual(XMPPLink.parse("xmpp:a@ex\(character)ample.org")?.jid, "a@ex\(character)ample.org".lowercased(), "domain \(character)")
        }
    }

    func testACharacterThatCannotBeInAUserIsNamedWithItsPosition() throws {
        for scalar in ["\"", "&", "'", ":", "<", ">", " ", "\t", "\n", "\u{0}", "\u{7F}", "\u{200B}", "\u{A0}", "\u{AD}"]
            as [Unicode.Scalar]
        {
            let name = "U+" + String(scalar.value, radix: 16)
            let rejection = try XCTUnwrap(XMPPLink.rejection(of: "xmpp:ab\(scalar)cd@example.org"), name)
            XCTAssertEqual(rejection.failure, .forbiddenInUser, name)
            XCTAssertEqual(rejection.part, "user", name)
            XCTAssertEqual(rejection.scalar, scalar, name)
            XCTAssertEqual(rejection.offset, 2, name)
            XCTAssertEqual(rejection.user?.unicodeScalars.count, 5, name)
            XCTAssertEqual(rejection.domain, "example.org", name)
        }
    }

    func testAnEscapedCharacterIsJudgedAfterItIsDecoded() {
        XCTAssertEqual(XMPPLink.parse("xmpp:caf%C3%A9@example.org")?.jid, "café@example.org")
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a%3Ab@example.org"), .forbiddenInUser)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a%zz@example.org"), .badEscape)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a%C3@example.org"), .badEscape)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a%00@example.org"), .badEscape)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a@example.org%zz"), .badEscape)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp://a%zz@example.org/room@example.org"), .badEscape)
    }

    func testDomainsAreCheckedLabelByLabel() {
        XCTAssertEqual(XMPPLink.parse("xmpp:a@münchen.de")?.jid, "a@münchen.de")
        XCTAssertEqual(XMPPLink.parse("xmpp:a@Mu\u{308}nchen.de")?.hasLocalPart, true)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a@ex!ample.org"), .badDomain)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a@exa%20mple.org"), .badDomain)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a@a..b"), .emptyDomainLabel)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a@example.org."), .emptyDomainLabel)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a@"), .badAddress)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:@example.org"), .badAddress)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a@b@c"), .badAddress)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:/room@example.org"), .badAddress)
        XCTAssertEqual(XMPPLink.failure(of: "xmpp:a@example.org/" + String(repeating: "r", count: 1100)), .badAddress)
    }

    func testARejectionDescribesTheLinkWithoutNeedingItsText() throws {
        let rejection = try XCTUnwrap(XMPPLink.rejection(of: "xmpp:room@exa mple.org?join;password=x"))
        XCTAssertEqual(rejection.failure, .badDomain)
        XCTAssertEqual(rejection.part, "domain")
        XCTAssertEqual(rejection.scalar, " ")
        XCTAssertEqual(rejection.offset, 3)
        XCTAssertEqual(rejection.user, "room")
        XCTAssertEqual(rejection.domain, "exa mple.org")
        XCTAssertEqual(rejection.query, "join;password=x")
        XCTAssertEqual(XMPPLink.rejection(of: "https://example.org")?.failure, .noScheme)
        XCTAssertNil(XMPPLink.rejection(of: "xmpp:room@example.org"))
    }

    // MARK: Actions

    func testQueryTypesPickTheAction() {
        XCTAssertEqual(XMPPLink.parse("xmpp:romeo@example.net?message;body=Hi")?.action, .message)
        XCTAssertEqual(XMPPLink.parse("xmpp:room@conference.example.net?join")?.action, .join(password: nil))
        XCTAssertEqual(XMPPLink.parse("xmpp:romeo@example.net?roster")?.action, .roster(name: nil))
        XCTAssertEqual(XMPPLink.parse("xmpp:romeo@example.net?subscribe")?.action, .roster(name: nil))
        XCTAssertEqual(XMPPLink.parse("xmpp:romeo@example.net?register;preauth=abc")?.action, .unsupported("register"))
        XCTAssertEqual(XMPPLink.parse("xmpp:romeo@example.net?pubsub;action=publish")?.action, .unsupported("pubsub"))
    }

    func testJoinAndRosterCarryTheirParameters() {
        XCTAssertEqual(
            XMPPLink.parse("xmpp:room@conference.example.net?join;password=s%3Dcret%3B")?.action,
            .join(password: "s=cret;"))
        XCTAssertEqual(
            XMPPLink.parse("xmpp:romeo@example.net?roster;name=Romeo%20M")?.action, .roster(name: "Romeo M"))
        XCTAssertEqual(XMPPLink.parse("xmpp:romeo@example.net?roster;name=%20")?.action, .roster(name: nil))
        XCTAssertEqual(
            XMPPLink.parse("xmpp:room@conference.example.net?join;password=")?.action, .join(password: nil))
    }

    func testBothSeparatorsAreAccepted() {
        XCTAssertEqual(XMPPLink.parse("xmpp:room@conference.example.net?join&password=x")?.action, .join(password: "x"))
        XCTAssertEqual(XMPPLink.parse("xmpp:room@conference.example.net?JOIN;PASSWORD=x")?.action, .join(password: "x"))
    }

    func testWhenSeveralActionsAreGivenTheSaferOnesLose() {
        XCTAssertEqual(XMPPLink.parse("xmpp:a@example.net?message;roster")?.action, .roster(name: nil))
        XCTAssertEqual(XMPPLink.parse("xmpp:a@example.net?roster;join")?.action, .join(password: nil))
        XCTAssertEqual(XMPPLink.parse("xmpp:a@example.net?message;omemo-sid-1=\(key)")?.action, .omemo([.init(deviceId: 1, fingerprint: key)]))
    }

    // MARK: OMEMO fingerprints

    func testFingerprintsAreReadWithOrWithoutTheKeyTypePrefix() {
        let link = XMPPLink.parse("xmpp:bob@example.org?omemo-sid-1=\(key);omemo-sid-2=05\(key.uppercased())")
        XCTAssertEqual(
            link?.action, .omemo([.init(deviceId: 1, fingerprint: key), .init(deviceId: 2, fingerprint: key)]))
    }

    func testMalformedFingerprintsAreSkipped() {
        XCTAssertEqual(XMPPLink.parse("xmpp:bob@example.org?omemo-sid-1=zz")?.action, .message)
        XCTAssertEqual(XMPPLink.parse("xmpp:bob@example.org?omemo-sid-x=\(key)")?.action, .message)
        XCTAssertEqual(XMPPLink.parse("xmpp:bob@example.org?omemo-sid-1=06\(key)")?.action, .message)
        XCTAssertEqual(
            XMPPLink.parse("xmpp:bob@example.org?omemo-sid-1=zz;omemo-sid-2=\(key)")?.action,
            .omemo([.init(deviceId: 2, fingerprint: key)]))
    }

    func testAtMostEightFingerprintsAreKept() {
        let items = (1...12).map { "omemo-sid-\($0)=\(key)" }.joined(separator: ";")
        guard case .omemo(let keys)? = XMPPLink.parse("xmpp:bob@example.org?\(items)")?.action else {
            return XCTFail("expected fingerprints")
        }
        XCTAssertEqual(keys.map(\.deviceId), Array(1...8).map { Int32($0) })
    }

    // MARK: Hostile input

    func testHostileInputIsBounded() {
        XCTAssertNil(XMPPLink.parse("xmpp:" + String(repeating: "a", count: 5000) + "@example.org"))
        let manyItems = "xmpp:a@example.org?" + (0..<5000).map { "x\($0)" }.joined(separator: ";")
        XCTAssertNil(XMPPLink.parse(manyItems))
        let shortButManyItems = "xmpp:a@example.org?" + String(repeating: ";join", count: 400)
        XCTAssertEqual(XMPPLink.parse(shortButManyItems)?.action, .join(password: nil))
        XCTAssertNil(XMPPLink.parse("xmpp:%%%@example.org"))
        XCTAssertNil(XMPPLink.parse("xmpp:\u{0}@example.org"))
    }

    // MARK: Fingerprint comparison

    func testComparisonSeparatesMatchingMismatchingAndUnknownDevices() {
        let known = [
            identity(deviceId: 1, key: key),
            identity(deviceId: 2, key: String(repeating: "cd", count: 32)),
        ]
        let result = FingerprintCheck.compare(
            scanned: [
                .init(deviceId: 1, fingerprint: key), .init(deviceId: 2, fingerprint: key),
                .init(deviceId: 3, fingerprint: key),
            ],
            with: known)
        XCTAssertEqual(result.matching, [1])
        XCTAssertEqual(result.mismatching, [2])
        XCTAssertEqual(result.unknown, [3])
        XCTAssertEqual(result.outcome, .mismatch)
    }

    func testComparisonOutcomes() {
        let known = [identity(deviceId: 1, key: key)]
        XCTAssertEqual(
            FingerprintCheck.compare(scanned: [.init(deviceId: 1, fingerprint: key)], with: known).outcome, .matches)
        XCTAssertEqual(
            FingerprintCheck.compare(scanned: [.init(deviceId: 9, fingerprint: key)], with: known).outcome,
            .unknownDevices)
        XCTAssertEqual(
            FingerprintCheck.compare(
                scanned: [.init(deviceId: 1, fingerprint: key), .init(deviceId: 9, fingerprint: key)], with: known
            ).outcome,
            .matches)
        XCTAssertEqual(FingerprintCheck.compare(scanned: [], with: known).outcome, .unknownDevices)
    }

    private func identity(deviceId: Int32, key: String) -> OMEMOIdentity {
        let bytes = stride(from: 0, to: key.count, by: 2).map { offset -> UInt8 in
            let start = key.index(key.startIndex, offsetBy: offset)
            return UInt8(key[start..<key.index(start, offsetBy: 2)], radix: 16)!
        }
        return OMEMOIdentity(
            name: "bob@example.org", deviceId: deviceId, publicKey: Data([0x05] + bytes),
            status: OMEMOIdentityStatus(trust: .undecided), isOwn: false)
    }
}
