import XCTest
@testable import MintzaCore

final class ConnectionTests: XCTestCase {
    func testBackoffDoublesAndCaps() {
        let policy = ReconnectPolicy(baseDelay: 1, maxDelay: 60, jitter: 0)
        XCTAssertEqual(policy.delay(forAttempt: 1, randomUnit: 0.5), 1)
        XCTAssertEqual(policy.delay(forAttempt: 2, randomUnit: 0.5), 2)
        XCTAssertEqual(policy.delay(forAttempt: 5, randomUnit: 0.5), 16)
        XCTAssertEqual(policy.delay(forAttempt: 7, randomUnit: 0.5), 60)
        XCTAssertEqual(policy.delay(forAttempt: 500, randomUnit: 0.5), 60)
    }

    func testBackoffJitterStaysWithinBounds() {
        let policy = ReconnectPolicy(baseDelay: 10, maxDelay: 60, jitter: 0.2)
        XCTAssertEqual(policy.delay(forAttempt: 1, randomUnit: 0), 8, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(forAttempt: 1, randomUnit: 1), 12, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(policy.delay(forAttempt: 10, randomUnit: 1), 60)
    }

    func testPermanentFailuresAreNotRetried() {
        let policy = ReconnectPolicy()
        XCTAssertFalse(policy.shouldRetry(after: .authenticationFailed))
        XCTAssertFalse(policy.shouldRetry(after: .certificateRejected))
        XCTAssertTrue(policy.shouldRetry(after: .timeout))
        XCTAssertTrue(policy.shouldRetry(after: .serverNotFound))
        XCTAssertTrue(policy.shouldRetry(after: .streamError("conflict")))
    }

    func testStatusFlags() {
        XCTAssertTrue(ConnectionStatus.connected.isConnected)
        XCTAssertTrue(ConnectionStatus.connecting.isWorking)
        XCTAssertTrue(ConnectionStatus.waitingToRetry(attempt: 2, delay: 4).isWorking)
        XCTAssertFalse(ConnectionStatus.failed(.timeout).isWorking)
        XCTAssertFalse(ConnectionStatus.offline.isConnected)
    }

    func testServerCapabilitiesSummary() {
        let caps = ServerCapabilities(features: ["urn:xmpp:mam:2", "urn:xmpp:carbons:2", "urn:xmpp:sm:3"])
        XCTAssertTrue(caps.supportsMAM)
        XCTAssertTrue(caps.supportsCarbons)
        XCTAssertFalse(caps.supportsPush)
        let byXep = Dictionary(uniqueKeysWithValues: caps.summary.map { ($0.xep, $0.isAvailable) })
        XCTAssertEqual(byXep["XEP-0313"], true)
        XCTAssertEqual(byXep["XEP-0357"], false)
        XCTAssertEqual(caps.summary.count, 6)
    }

    func testLoginAddressParsing() throws {
        XCTAssertEqual(try LoginAddress.parse("  Martin@Snikket.Example.org ").bareString, "martin@snikket.example.org")
        XCTAssertEqual(try LoginAddress.parse("xmpp:ana@example.org").bareString, "ana@example.org")
        XCTAssertEqual(try LoginAddress.parse("ana@example.org/phone").description, "ana@example.org")
        XCTAssertThrowsError(try LoginAddress.parse("   ")) { XCTAssertEqual($0 as? LoginAddressError, .empty) }
        XCTAssertThrowsError(try LoginAddress.parse("example.org")) { XCTAssertEqual($0 as? LoginAddressError, .missingUser) }
        XCTAssertThrowsError(try LoginAddress.parse("ana@")) { XCTAssertEqual($0 as? LoginAddressError, .invalid) }
        XCTAssertThrowsError(try LoginAddress.parse("a b@example.org")) { XCTAssertEqual($0 as? LoginAddressError, .invalid) }
        XCTAssertThrowsError(try LoginAddress.parse("ana@.example.org")) { XCTAssertEqual($0 as? LoginAddressError, .invalid) }
    }
}

final class ContactStoreTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!

    override func setUp() async throws {
        store = ChatStore(database: try MintzaDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    func testBlockingUpsertUpdatesExistingRow() throws {
        let id = account.id!
        try store.upsertContactBlocking(Contact(accountId: id, jid: "bob@example.org", name: "Bob", groups: ["Friends"]))
        try store.upsertContactBlocking(
            Contact(accountId: id, jid: "bob@example.org", name: "Robert", subscription: .both, groups: ["Friends", "Work"]))
        let all = try store.contactsBlocking(accountId: id)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].name, "Robert")
        XCTAssertEqual(all[0].subscription, .both)
        XCTAssertEqual(all[0].groups, ["Friends", "Work"])
        XCTAssertTrue(all[0].subscription.receivesPresence)
    }

    func testDeleteAndLookup() throws {
        let id = account.id!
        try store.upsertContactBlocking(Contact(accountId: id, jid: "a@example.org"))
        try store.upsertContactBlocking(Contact(accountId: id, jid: "b@example.org"))
        XCTAssertNotNil(try store.contactBlocking(accountId: id, jid: "a@example.org"))
        try store.deleteContactBlocking(accountId: id, jid: "a@example.org")
        XCTAssertNil(try store.contactBlocking(accountId: id, jid: "a@example.org"))
        XCTAssertEqual(try store.contactsBlocking(accountId: id).map(\.jid), ["b@example.org"])
        try store.deleteAllContactsBlocking(accountId: id)
        XCTAssertTrue(try store.contactsBlocking(accountId: id).isEmpty)
    }

    func testContactsAreSortedIgnoringCaseAndDiacritics() async throws {
        let id = account.id!
        try await store.upsertContact(Contact(accountId: id, jid: "z@example.org", name: "álvaro"))
        try await store.upsertContact(Contact(accountId: id, jid: "y@example.org", name: "Beatriz"))
        try await store.upsertContact(Contact(accountId: id, jid: "a@example.org", name: "alba"))
        try await store.upsertContact(Contact(accountId: id, jid: "c@example.org"))
        let names = try await store.contacts(accountId: id).map(\.displayName)
        XCTAssertEqual(names, ["alba", "álvaro", "Beatriz", "c@example.org"])
    }

    func testRemovingAccountCascades() async throws {
        let id = account.id!
        try await store.upsertContact(Contact(accountId: id, jid: "bob@example.org"))
        _ = try await store.conversation(accountId: id, jid: "bob@example.org", kind: .chat)
        try await store.removeAccount(id: id)
        let accounts = try await store.accounts()
        XCTAssertTrue(accounts.isEmpty)
        let contacts = try await store.contacts(accountId: id)
        XCTAssertTrue(contacts.isEmpty)
    }

    func testDemoSeedCreatesContacts() async throws {
        let demo = try await DemoSeeder.seed(into: store)
        let contacts = try await store.contacts(accountId: demo.id!)
        XCTAssertEqual(contacts.count, 4)
        XCTAssertTrue(DemoSeeder.onlineJids.isSubset(of: Set(contacts.map(\.jid))))
    }
}
