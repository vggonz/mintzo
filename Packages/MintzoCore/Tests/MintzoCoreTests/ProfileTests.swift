import XCTest

@testable import MintzoCore

final class ProfileTests: XCTestCase {
    func testAvailabilityRoundTripsThroughShow() {
        XCTAssertNil(Availability.available.show)
        XCTAssertEqual(Availability.away.show, "away")
        XCTAssertEqual(Availability.doNotDisturb.show, "dnd")
        XCTAssertEqual(Availability(show: nil), .available)
        XCTAssertEqual(Availability(show: "chat"), .available)
        XCTAssertEqual(Availability(show: "xa"), .away)
        XCTAssertEqual(Availability(show: "dnd"), .doNotDisturb)
        XCTAssertEqual(Availability(show: "nonsense"), .available)
    }

    func testIdleTimeReadsXEP0082DatesAndIgnoresNonsense() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fiveMinutesAgo = now.addingTimeInterval(-300)
        XCTAssertEqual(IdleTime.parse(IdleTime.timestamp(fiveMinutesAgo), now: now), fiveMinutesAgo)
        // An offset instead of Z names the same moment: 08:00 at +01:00 is 07:00 UTC, an hour before `now`.
        XCTAssertEqual(IdleTime.parse("2027-01-15T08:00:00+01:00", now: now), now.addingTimeInterval(-3600))
        XCTAssertEqual(IdleTime.parse("2027-01-15T07:00:00Z", now: now), now.addingTimeInterval(-3600))
        // Fractional seconds are valid too.
        XCTAssertNotNil(IdleTime.parse("2027-01-15T07:55:00.250Z", now: now))
        XCTAssertNil(IdleTime.parse(nil, now: now))
        XCTAssertNil(IdleTime.parse("", now: now))
        XCTAssertNil(IdleTime.parse("yesterday", now: now))
        XCTAssertNil(IdleTime.parse(String(repeating: "1", count: 500), now: now))
    }

    func testIdleTimeBoundsWhatIsBelievable() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // A little ahead of our clock is skew: it counts as now.
        XCTAssertEqual(IdleTime.parse(IdleTime.timestamp(now.addingTimeInterval(60)), now: now), now)
        XCTAssertNil(IdleTime.parse(IdleTime.timestamp(now.addingTimeInterval(3600)), now: now))
        XCTAssertNil(IdleTime.parse(IdleTime.timestamp(now.addingTimeInterval(-40 * 24 * 3600)), now: now))
        XCTAssertNotNil(IdleTime.parse(IdleTime.timestamp(now.addingTimeInterval(-24 * 3600)), now: now))
    }

    func testIdleTimestampIsUTCToTheSecond() {
        XCTAssertEqual(IdleTime.timestamp(Date(timeIntervalSince1970: 1_800_000_000.7)), "2027-01-15T08:00:00Z")
    }

    func testContactPresenceKeepsIdleTime() {
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(ContactPresence(availability: .available, status: nil, idleSince: since).idleSince, since)
        XCTAssertNil(ContactPresence(availability: .available, status: nil).idleSince)
    }

    func testContactStatusTextIsOneBoundedLine() {
        XCTAssertNil(ContactPresence(availability: .away, status: "  \n ").status)
        XCTAssertEqual(ContactPresence(availability: .away, status: " lunch\nback soon ").status, "lunch back soon")
        XCTAssertEqual(ContactPresence(availability: .away, status: String(repeating: "x", count: 500)).status?.count, 200)
    }

    func testOwnStatusSendsNothingForBlankText() {
        XCTAssertNil(OwnStatus(message: "   ").statusText)
        XCTAssertEqual(OwnStatus(message: " On holiday ").statusText, "On holiday")
        XCTAssertEqual(OwnStatus(message: String(repeating: "a", count: 300)).statusText?.count, OwnStatus.maxMessageLength)
    }

    func testBirthdayMustBeARealDate() {
        XCTAssertTrue(ContactCard.isValidBirthday(""))
        XCTAssertTrue(ContactCard.isValidBirthday("1990-02-28"))
        XCTAssertTrue(ContactCard.isValidBirthday("2024-02-29"))
        XCTAssertFalse(ContactCard.isValidBirthday("2023-02-29"))
        XCTAssertFalse(ContactCard.isValidBirthday("1990-13-01"))
        XCTAssertFalse(ContactCard.isValidBirthday("90-1-1"))
        XCTAssertFalse(ContactCard.isValidBirthday("yesterday"))
    }

    func testWebsiteIsALinkOnlyForHttp() {
        XCTAssertEqual(ContactCard(website: "https://example.org/me").websiteURL?.host, "example.org")
        XCTAssertNil(ContactCard(website: "javascript:alert(1)").websiteURL)
        XCTAssertNil(ContactCard(website: "tel:+34600000000").websiteURL)
        XCTAssertNil(ContactCard(website: "example.org").websiteURL)
    }

    func testCardTrimsAndKnowsWhenEmpty() {
        XCTAssertTrue(ContactCard().isEmpty)
        let card = ContactCard(fullName: "  Ana  ", note: "\nhi\n")
        XCTAssertFalse(card.isEmpty)
        XCTAssertEqual(card.trimmed.fullName, "Ana")
        XCTAssertEqual(card.trimmed.note, "hi")
        XCTAssertTrue(ContactCard(fullName: "  ").trimmed.isEmpty)
    }

    func testArchivePolicyMapsToTheProtocolValues() {
        for policy in ArchivePolicy.allCases { XCTAssertEqual(ArchivePolicy(xmppValue: policy.xmppValue), policy) }
        XCTAssertEqual(ArchivePolicy.contacts.xmppValue, "roster")
        XCTAssertNil(ArchivePolicy(xmppValue: "sometimes"))
    }

    func testEntityTimeOffsets() {
        XCTAssertEqual(EntityTime.offset(from: "+01:00"), 3600)
        XCTAssertEqual(EntityTime.offset(from: "-05:30"), -19800)
        XCTAssertEqual(EntityTime.offset(from: "Z"), 0)
        XCTAssertNil(EntityTime.offset(from: "01:00"))
        XCTAssertNil(EntityTime.offset(from: "+25:00"))
        XCTAssertNil(EntityTime.offset(from: "+01:75"))
        XCTAssertEqual(EntityTime.offsetText(3600), "+01:00")
        XCTAssertEqual(EntityTime.offsetText(-19800), "-05:30")
        XCTAssertEqual(EntityTime.offsetText(0), "+00:00")
    }

    func testEntityTimeShowsTheContactsClock() {
        // 2026-12-18T10:10:00Z
        let now = Date(timeIntervalSince1970: 1_797_588_600)
        XCTAssertEqual(EntityTime(utc: now, offset: 0).localTimeText(at: now), "10:10")
        XCTAssertEqual(EntityTime(utc: now, offset: 3600).localTimeText(at: now), "11:10")
        XCTAssertEqual(EntityTime(utc: now, offset: -19800).localTimeText(at: now), "04:40")
        XCTAssertEqual(EntityTime(utc: now, offset: 15 * 3600).localTimeText(at: now), "01:10")
    }

    func testRegistrationFormTracksWhatIsMissing() {
        var form = RegistrationForm(
            instructions: "Pick a name",
            fields: [
                RegistrationField(name: "username", label: "Username", kind: .text, isRequired: true),
                RegistrationField(name: "password", label: "Password", kind: .secret, isRequired: true),
                RegistrationField(name: "email", label: "Email", kind: .text),
                RegistrationField(name: "intro", label: "Terms", kind: .note, isRequired: true, value: "Be kind"),
            ],
            hiddenValues: ["token": "abc"], usesDataForm: true)
        XCTAssertTrue(form.isSupported)
        XCTAssertEqual(form.missingRequiredFields.map(\.name), ["username", "password"])
        form.set("ana", for: "username")
        form.set("  ", for: "password")
        XCTAssertEqual(form.missingRequiredFields.map(\.name), ["password"])
        form.set("secret", for: "password")
        XCTAssertTrue(form.missingRequiredFields.isEmpty)
        XCTAssertEqual(form.answers.map(\.name), ["token", "username", "password"])
        XCTAssertEqual(form.value(of: "username"), "ana")
    }

    func testFormWithACaptchaIsNotSupported() {
        let form = RegistrationForm(
            fields: [RegistrationField(name: "username", label: "Username", kind: .text)], unsupportedFields: ["ocr"])
        XCTAssertFalse(form.isSupported)
        XCTAssertFalse(RegistrationForm().isSupported)
    }

    func testAccountFailuresFromStanzaConditions() {
        XCTAssertEqual(AccountFailure(condition: "conflict"), .usernameTaken)
        XCTAssertEqual(AccountFailure(condition: "not-acceptable"), .invalidInput)
        XCTAssertEqual(AccountFailure(condition: "forbidden"), .notAllowed)
        XCTAssertEqual(AccountFailure(condition: "service-unavailable"), .notOffered)
        XCTAssertEqual(AccountFailure(condition: nil, text: "boom"), .other("boom"))
    }

    func testAccountFailuresFromConnectionFailures() {
        XCTAssertEqual(AccountFailure(ConnectionFailure.certificateRejected), .certificateRejected)
        XCTAssertEqual(AccountFailure(ConnectionFailure.serverNotFound), .unreachable)
        XCTAssertEqual(AccountFailure(ConnectionFailure.timeout), .unreachable)
        XCTAssertEqual(AccountFailure(ConnectionFailure.connectionLost), .unreachable)
        XCTAssertEqual(AccountFailure(ConnectionFailure.streamError("x")), .other("x"))
    }
}
