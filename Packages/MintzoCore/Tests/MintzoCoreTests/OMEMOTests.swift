import XCTest
@testable import MintzoCore

final class OMEMOStoreTests: XCTestCase {
    private var database: MintzoDatabase!
    private var chat: ChatStore!
    private var account: Account!
    private var store: OMEMOStore!
    private let key1 = Data([0x05] + [UInt8](repeating: 0xAB, count: 32))
    private let key2 = Data([0x05] + [UInt8](repeating: 0xCD, count: 32))

    override func setUp() async throws {
        database = try MintzoDatabase.inMemory()
        chat = ChatStore(database: database)
        account = try await chat.upsertAccount(jid: "me@example.org")
        store = OMEMOStore(database: database, accountId: account.id!, ownJid: "me@example.org")
    }

    func testOwnIdentityRoundTrip() {
        XCTAssertEqual(store.registrationId(), 0)
        XCTAssertNil(store.identityKeyPair())
        XCTAssertTrue(store.saveOwnIdentity(registrationId: 4242, keyPair: Data([1, 2, 3]), publicKey: key1))
        XCTAssertEqual(store.registrationId(), 4242)
        XCTAssertEqual(store.identityKeyPair(), Data([1, 2, 3]))
        let own = store.identity(name: "me@example.org", deviceId: 4242)
        XCTAssertEqual(own?.isOwn, true)
        XCTAssertEqual(own?.publicKey, key1)
    }

    func testNewDeviceIsTrustedAtFirstSight() {
        XCTAssertTrue(store.saveIdentity(name: "bob@example.org", deviceId: 7, publicKey: key1))
        let identity = store.identity(name: "bob@example.org", deviceId: 7)
        XCTAssertEqual(identity?.status, OMEMOIdentityStatus(trust: .trusted))
        XCTAssertTrue(identity?.status.canReceiveMessages ?? false)
    }

    func testNewDeviceOfAContactWithAVerifiedKeyNeedsADecision() {
        store.saveIdentity(name: "bob@example.org", deviceId: 7, publicKey: key1)
        store.setTrust(.verified, name: "bob@example.org", deviceId: 7)
        store.saveIdentity(name: "bob@example.org", deviceId: 8, publicKey: key2)
        let added = store.identity(name: "bob@example.org", deviceId: 8)
        XCTAssertEqual(added?.status.trust, .undecided)
        XCTAssertFalse(added?.status.canReceiveMessages ?? true)
        store.setTrust(.trusted, name: "bob@example.org", deviceId: 8)
        XCTAssertTrue(store.identity(name: "bob@example.org", deviceId: 8)?.status.canReceiveMessages ?? false)
    }

    func testOwnVerifiedKeyDoesNotBlockOtherOwnDevices() {
        store.saveOwnIdentity(registrationId: 1, keyPair: Data([1]), publicKey: key1)
        store.saveIdentity(name: "me@example.org", deviceId: 2, publicKey: key2)
        XCTAssertEqual(store.identity(name: "me@example.org", deviceId: 2)?.status.trust, .trusted)
    }

    func testNewOwnDeviceNeedsADecisionOnceAnotherOwnDeviceIsVerified() {
        store.saveOwnIdentity(registrationId: 1, keyPair: Data([1]), publicKey: key1)
        store.saveIdentity(name: "me@example.org", deviceId: 2, publicKey: key2)
        store.storeSession(Data([2]), name: "me@example.org", deviceId: 2)
        store.setTrust(.verified, name: "me@example.org", deviceId: 2)

        store.saveIdentity(name: "me@example.org", deviceId: 3, publicKey: key2 + Data([3]))
        store.storeSession(Data([3]), name: "me@example.org", deviceId: 3)
        let added = store.identity(name: "me@example.org", deviceId: 3)
        XCTAssertEqual(added?.status.trust, .undecided)
        XCTAssertFalse(added?.status.canReceiveMessages ?? true)
        XCTAssertEqual(
            store.sessionDevices(name: "me@example.org", activeAndTrusted: true), [2],
            "a device that needs a decision gets no copies of what this device sends")
        XCTAssertEqual(store.identity(name: "me@example.org", deviceId: 1)?.status.trust, .trusted, "this device is untouched")

        store.setTrust(.trusted, name: "me@example.org", deviceId: 3)
        XCTAssertEqual(store.sessionDevices(name: "me@example.org", activeAndTrusted: true), [2, 3])
    }

    func testInactiveVerifiedOwnDeviceStillCountsAsVerified() {
        store.saveIdentity(name: "me@example.org", deviceId: 2, publicKey: key1)
        store.setTrust(.verified, name: "me@example.org", deviceId: 2)
        store.setActive(false, name: "me@example.org", deviceId: 2)
        store.saveIdentity(name: "me@example.org", deviceId: 3, publicKey: key2)
        XCTAssertEqual(store.identity(name: "me@example.org", deviceId: 3)?.status.trust, .undecided)
    }

    func testStoredOwnIdentityIsNeverReplaced() {
        XCTAssertTrue(store.saveOwnIdentity(registrationId: 4242, keyPair: Data([1, 2, 3]), publicKey: key1))
        XCTAssertTrue(store.saveOwnIdentity(registrationId: 4242, keyPair: Data([1, 2, 3]), publicKey: key1), "saving it again is fine")

        XCTAssertFalse(store.saveOwnIdentity(registrationId: 7, keyPair: Data([9, 9]), publicKey: key2))
        XCTAssertEqual(store.registrationId(), 4242)
        XCTAssertEqual(store.identityKeyPair(), Data([1, 2, 3]))
        XCTAssertEqual(store.identity(name: "me@example.org", deviceId: 4242)?.publicKey, key1)
        XCTAssertNil(store.identity(name: "me@example.org", deviceId: 7))
        XCTAssertEqual((try? store.hasOwnIdentity()), true)
    }

    func testWipingAllowsANewOwnIdentity() {
        store.saveOwnIdentity(registrationId: 4242, keyPair: Data([1, 2, 3]), publicKey: key1)
        store.wipe()
        XCTAssertEqual((try? store.hasOwnIdentity()), false)
        XCTAssertTrue(store.saveOwnIdentity(registrationId: 7, keyPair: Data([9, 9]), publicKey: key2))
        XCTAssertEqual(store.registrationId(), 7)
        XCTAssertEqual(store.identity(name: "me@example.org", deviceId: 7)?.isOwn, true)
        XCTAssertNil(store.identity(name: "me@example.org", deviceId: 4242))
    }

    func testUselessStoredIdentityMayBeReplaced() async throws {
        let accountId = account.id!
        try await database.writer.write { db in
            try db.execute(
                sql: "INSERT INTO omemo_account (accountId, registrationId, identityKeyPair) VALUES (?, 0, ?)",
                arguments: [accountId, Data()])
        }
        XCTAssertEqual((try? store.hasOwnIdentity()), false)
        XCTAssertTrue(store.saveOwnIdentity(registrationId: 7, keyPair: Data([9]), publicKey: key1))
        XCTAssertEqual(store.registrationId(), 7)
    }

    func testDeviceClaimingToBeThisOneDoesNotReplaceItsKey() {
        store.saveOwnIdentity(registrationId: 1, keyPair: Data([1]), publicKey: key1)
        XCTAssertTrue(store.saveIdentity(name: "me@example.org", deviceId: 1, publicKey: key1), "the same key is no change")
        XCTAssertFalse(store.saveIdentity(name: "me@example.org", deviceId: 1, publicKey: key2))
        let own = store.identity(name: "me@example.org", deviceId: 1)
        XCTAssertEqual(own?.publicKey, key1)
        XCTAssertEqual(own?.isOwn, true)
        XCTAssertEqual(own?.status.trust, .trusted)
        XCTAssertFalse(store.isTrusted(name: "me@example.org", deviceId: 1, publicKey: key2))
    }

    func testChangedKeyOfAContactDeviceStaysUndecidedUntilTheUserDecides() {
        store.saveIdentity(name: "bob@example.org", deviceId: 7, publicKey: key1)
        XCTAssertTrue(store.saveIdentity(name: "bob@example.org", deviceId: 7, publicKey: key2))
        let changed = store.identity(name: "bob@example.org", deviceId: 7)
        XCTAssertEqual(changed?.publicKey, key2)
        XCTAssertEqual(changed?.status.trust, .undecided)
    }

    func testChangedKeyForKnownDeviceIsNotTrusted() {
        store.saveIdentity(name: "bob@example.org", deviceId: 7, publicKey: key1)
        XCTAssertTrue(store.isTrusted(name: "bob@example.org", deviceId: 7, publicKey: key1))
        XCTAssertFalse(store.isTrusted(name: "bob@example.org", deviceId: 7, publicKey: key2))
        XCTAssertTrue(store.isTrusted(name: "bob@example.org", deviceId: 9, publicKey: key2), "unknown devices are accepted")
        store.setTrust(.compromised, name: "bob@example.org", deviceId: 7)
        XCTAssertFalse(store.isTrusted(name: "bob@example.org", deviceId: 7, publicKey: key1))
    }

    func testActiveFlagKeepsTheTrustLevel() {
        store.saveIdentity(name: "bob@example.org", deviceId: 7, publicKey: key1)
        store.setTrust(.verified, name: "bob@example.org", deviceId: 7)
        store.setActive(false, name: "bob@example.org", deviceId: 7)
        var status = store.identity(name: "bob@example.org", deviceId: 7)?.status
        XCTAssertEqual(status, OMEMOIdentityStatus(trust: .verified, isActive: false))
        XCTAssertEqual(status?.rawValue, 5)
        XCTAssertFalse(status?.canReceiveMessages ?? true)
        store.setActive(true, name: "bob@example.org", deviceId: 7)
        status = store.identity(name: "bob@example.org", deviceId: 7)?.status
        XCTAssertEqual(status?.rawValue, 4)
    }

    func testStatusRawValuesMatchTheSignalLibraryWrapper() {
        let expected: [(Int, OMEMOTrust, Bool)] = [
            (-2, .compromised, true), (-1, .compromised, false), (0, .undecided, true), (1, .undecided, false),
            (2, .trusted, true), (3, .trusted, false), (4, .verified, true), (5, .verified, false),
        ]
        for (raw, trust, active) in expected {
            XCTAssertEqual(OMEMOIdentityStatus(rawValue: raw), OMEMOIdentityStatus(trust: trust, isActive: active))
        }
        XCTAssertNil(OMEMOIdentityStatus(rawValue: 6))
    }

    func testSessionDevicesLeaveOutUntrustedAndInactiveOnes() {
        for device: Int32 in [1, 2, 3, 4] {
            store.saveIdentity(name: "bob@example.org", deviceId: device, publicKey: key1 + Data([UInt8(device)]))
            XCTAssertTrue(store.storeSession(Data([UInt8(device)]), name: "bob@example.org", deviceId: device))
        }
        store.setTrust(.undecided, name: "bob@example.org", deviceId: 2)
        store.setActive(false, name: "bob@example.org", deviceId: 3)
        XCTAssertEqual(store.sessionDevices(name: "bob@example.org", activeAndTrusted: true), [1, 4])
        XCTAssertEqual(store.sessionDevices(name: "bob@example.org", activeAndTrusted: false), [1, 2, 3, 4])
        XCTAssertEqual(store.sessionDevices(name: "carol@example.org", activeAndTrusted: true), [])
    }

    func testActivityOnlyMovesForwardAndKeepsTheLastKnownResource() {
        store.saveIdentity(name: "bob@example.org", deviceId: 7, publicKey: key1)
        let first = store.identity(name: "bob@example.org", deviceId: 7)
        XCTAssertNotNil(first?.firstSeenAt)
        XCTAssertNil(first?.lastSeenAt)

        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        store.recordActivity(name: "bob@example.org", deviceId: 7, resource: "Client.x7Kq", at: t1)
        store.recordActivity(name: "bob@example.org", deviceId: 7, resource: "Old", at: t1.addingTimeInterval(-3600))
        var device = store.identity(name: "bob@example.org", deviceId: 7)
        XCTAssertEqual(device?.lastSeenAt, t1, "older history does not move it back")
        XCTAssertEqual(device?.lastResource, "Client.x7Kq")

        store.recordActivity(name: "bob@example.org", deviceId: 7, resource: nil, at: t1.addingTimeInterval(60))
        device = store.identity(name: "bob@example.org", deviceId: 7)
        XCTAssertEqual(device?.lastSeenAt, t1.addingTimeInterval(60))
        XCTAssertEqual(device?.lastResource, "Client.x7Kq", "a message without a resource keeps the known one")
    }

    func testForgettingADeviceDropsItsSessionButNeverTheOwnDevice() {
        store.saveOwnIdentity(registrationId: 1, keyPair: Data([1]), publicKey: key1)
        store.saveIdentity(name: "me@example.org", deviceId: 2, publicKey: key2)
        store.storeSession(Data([9]), name: "me@example.org", deviceId: 2)
        XCTAssertFalse(store.deleteIdentity(name: "me@example.org", deviceId: 1), "this device stays")
        XCTAssertNotNil(store.identity(name: "me@example.org", deviceId: 1))

        XCTAssertTrue(store.deleteIdentity(name: "me@example.org", deviceId: 2))
        XCTAssertNil(store.identity(name: "me@example.org", deviceId: 2))
        XCTAssertNil(store.sessionRecord(name: "me@example.org", deviceId: 2))
        XCTAssertFalse(store.deleteIdentity(name: "me@example.org", deviceId: 2))
    }

    func testSessionsAreReplacedAndDeleted() {
        store.storeSession(Data([1]), name: "bob@example.org", deviceId: 7)
        store.storeSession(Data([2]), name: "bob@example.org", deviceId: 7)
        XCTAssertEqual(store.sessionRecord(name: "bob@example.org", deviceId: 7), Data([2]))
        XCTAssertTrue(store.containsSession(name: "bob@example.org", deviceId: 7))
        XCTAssertTrue(store.deleteSession(name: "bob@example.org", deviceId: 7))
        XCTAssertFalse(store.containsSession(name: "bob@example.org", deviceId: 7))
        store.storeSession(Data([1]), name: "bob@example.org", deviceId: 1)
        store.storeSession(Data([1]), name: "bob@example.org", deviceId: 2)
        XCTAssertTrue(store.deleteAllSessions(name: "bob@example.org"))
        XCTAssertEqual(store.sessionDevices(name: "bob@example.org", activeAndTrusted: false), [])
    }

    func testPreKeys() {
        XCTAssertEqual(store.currentPreKeyId(), 0)
        for id: UInt32 in 1...5 { XCTAssertTrue(store.storePreKey(Data([UInt8(id)]), id: id)) }
        XCTAssertEqual(store.currentPreKeyId(), 5)
        XCTAssertEqual(store.preKey(id: 3), Data([3]))
        XCTAssertTrue(store.deletePreKey(id: 3))
        XCTAssertNil(store.preKey(id: 3))
        XCTAssertFalse(store.deletePreKey(id: 3))
    }

    func testSignedPreKeys() {
        XCTAssertEqual(store.signedPreKeyCount(), 0)
        XCTAssertTrue(store.storeSignedPreKey(Data([9]), id: 1))
        XCTAssertEqual(store.signedPreKeyCount(), 1)
        XCTAssertEqual(store.signedPreKey(id: 1), Data([9]))
        XCTAssertTrue(store.deleteSignedPreKey(id: 1))
        XCTAssertEqual(store.signedPreKeyCount(), 0)
    }

    func testKeysAreKeptPerAccountAndWipedWithThem() async throws {
        let other = try await chat.upsertAccount(jid: "other@example.org")
        let otherStore = OMEMOStore(database: database, accountId: other.id!, ownJid: "other@example.org")
        store.storePreKey(Data([1]), id: 1)
        otherStore.storePreKey(Data([2]), id: 1)
        XCTAssertEqual(store.preKey(id: 1), Data([1]))
        XCTAssertEqual(otherStore.preKey(id: 1), Data([2]))
        store.wipe()
        XCTAssertNil(store.preKey(id: 1))
        XCTAssertEqual(otherStore.preKey(id: 1), Data([2]))
    }

    func testRemovingTheAccountRemovesItsKeys() async throws {
        store.saveOwnIdentity(registrationId: 5, keyPair: Data([1]), publicKey: key1)
        store.storeSession(Data([1]), name: "bob@example.org", deviceId: 1)
        let accountId = account.id!
        try await database.writer.write { db in
            try db.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [accountId])
        }
        XCTAssertEqual(store.registrationId(), 0)
        XCTAssertFalse(store.containsSession(name: "bob@example.org", deviceId: 1))
    }
}

final class OMEMOStoreUnreadableDatabaseTests: XCTestCase {
    private let key1 = Data([0x05] + [UInt8](repeating: 0xAB, count: 32))
    private let key2 = Data([0x05] + [UInt8](repeating: 0xCD, count: 32))

    private func makeStore() async throws -> (MintzoDatabase, OMEMOStore) {
        let database = try MintzoDatabase.inMemory()
        let account = try await ChatStore(database: database).upsertAccount(jid: "me@example.org")
        return (database, OMEMOStore(database: database, accountId: account.id!, ownJid: "me@example.org"))
    }

    func testAnUnreadableIdentityIsAnErrorNotAnAbsentOne() async throws {
        let (database, store) = try await makeStore()
        XCTAssertEqual((try? store.hasOwnIdentity()), false)
        XCTAssertTrue(store.saveOwnIdentity(registrationId: 4242, keyPair: Data([1, 2, 3]), publicKey: key1))
        XCTAssertEqual((try? store.hasOwnIdentity()), true)

        try await database.writer.write { db in try db.execute(sql: "ALTER TABLE omemo_account RENAME TO omemo_account_moved") }
        XCTAssertThrowsError(try store.hasOwnIdentity())
        XCTAssertEqual(store.registrationId(), 0, "the plain accessors can only say 'nothing'")
        XCTAssertFalse(store.saveOwnIdentity(registrationId: 7, keyPair: Data([9]), publicKey: key2))

        try await database.writer.write { db in try db.execute(sql: "ALTER TABLE omemo_account_moved RENAME TO omemo_account") }
        XCTAssertEqual(store.registrationId(), 4242)
        XCTAssertEqual(store.identityKeyPair(), Data([1, 2, 3]))
        XCTAssertEqual(store.identity(name: "me@example.org", deviceId: 4242)?.publicKey, key1)
    }

    func testAnUnreadableRecordIsNotAnUnknownDevice() async throws {
        let (database, store) = try await makeStore()
        store.saveIdentity(name: "bob@example.org", deviceId: 7, publicKey: key1)
        XCTAssertTrue(store.isTrusted(name: "bob@example.org", deviceId: 7, publicKey: key1))
        XCTAssertTrue(store.isTrusted(name: "bob@example.org", deviceId: 8, publicKey: key2), "unknown devices are accepted")

        try await database.writer.write { db in try db.execute(sql: "ALTER TABLE omemo_identity RENAME TO omemo_identity_moved") }
        XCTAssertFalse(store.isTrusted(name: "bob@example.org", deviceId: 7, publicKey: key2))
        XCTAssertFalse(store.isTrusted(name: "bob@example.org", deviceId: 8, publicKey: key2))

        try await database.writer.write { db in try db.execute(sql: "ALTER TABLE omemo_identity_moved RENAME TO omemo_identity") }
        XCTAssertTrue(store.isTrusted(name: "bob@example.org", deviceId: 7, publicKey: key1))
        XCTAssertFalse(store.isTrusted(name: "bob@example.org", deviceId: 7, publicKey: key2))
    }
}

final class OMEMOFingerprintTests: XCTestCase {
    private let key = Data([0x05] + (0..<32).map { UInt8($0) })

    func testHexDropsTheKeyTypePrefix() {
        let hex = OMEMOFingerprint.hex(key)
        XCTAssertEqual(hex.count, 64)
        XCTAssertTrue(hex.hasPrefix("000102030405"))
        XCTAssertEqual(OMEMOFingerprint.hex(Data(key.dropFirst())), hex)
    }

    func testGroupsOfEight() {
        XCTAssertEqual(OMEMOFingerprint.grouped("0123456789abcdef0123"), "01234567 89abcdef 0123")
        XCTAssertEqual(OMEMOFingerprint.grouped(""), "")
    }

    func testQRRoundTripKeepsTheInteropFormat() throws {
        let uri = OMEMOFingerprint.qrURI(jid: "bob@example.org", deviceId: 123, publicKey: key)
        XCTAssertTrue(uri.hasPrefix("xmpp:bob@example.org?omemo-sid-123=05"))
        let parsed = try XCTUnwrap(OMEMOFingerprint.parse(uri: uri))
        XCTAssertEqual(parsed.jid, "bob@example.org")
        XCTAssertEqual(parsed.keys, [.init(deviceId: 123, fingerprint: OMEMOFingerprint.hex(key))])
    }

    func testParseAcceptsSeveralKeysAndShortFingerprints() throws {
        let short = OMEMOFingerprint.hex(key)
        let parsed = try XCTUnwrap(OMEMOFingerprint.parse(uri: "xmpp:bob@example.org?omemo-sid-1=\(short);omemo-sid-2=05\(short)"))
        XCTAssertEqual(parsed.keys.map(\.deviceId), [1, 2])
        XCTAssertEqual(Set(parsed.keys.map(\.fingerprint)), [short])
    }

    func testParseRejectsOtherContent() {
        XCTAssertNil(OMEMOFingerprint.parse(uri: "https://example.org"))
        XCTAssertNil(OMEMOFingerprint.parse(uri: "xmpp:bob@example.org"))
        XCTAssertNil(OMEMOFingerprint.parse(uri: "xmpp:bob@example.org?omemo-sid-1=zz"))
        XCTAssertNil(OMEMOFingerprint.parse(uri: "xmpp:bob@example.org?join"))
    }
}

final class OMEMOChatTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    private func incoming(
        _ stanzaId: String, serverId: String? = nil, encrypted: Bool, failed: Bool = false, jid: String = "bob@example.org"
    ) -> IncomingMessage {
        IncomingMessage(
            accountId: account.id!, conversationJid: jid, kind: .chat, stanzaId: stanzaId, serverId: serverId,
            senderJid: jid, direction: .incoming, body: failed ? "" : "hello", sentAt: t0, isEncrypted: encrypted,
            decryptionFailed: failed)
    }

    private func conversation(_ jid: String = "bob@example.org") async throws -> Conversation {
        try await store.conversation(accountId: account.id!, jid: jid, kind: .chat)
    }

    func testAnEncryptedMessageTurnsOMEMOOnForAnUndecidedChat() async throws {
        _ = try await store.ingest(incoming("m1", encrypted: false))
        var chat = try await conversation()
        XCTAssertFalse(chat.omemoEnabled)
        _ = try await store.ingest(incoming("m2", encrypted: true))
        chat = try await conversation()
        XCTAssertTrue(chat.omemoEnabled)
        XCTAssertFalse(chat.omemoPinned)
    }

    func testAnUnreadableEncryptedMessageAlsoTurnsOMEMOOn() async throws {
        _ = try await store.ingest(incoming("m1", encrypted: true, failed: true))
        let chat = try await conversation()
        XCTAssertTrue(chat.omemoEnabled)
    }

    func testAChoiceOfTheUserIsNeverOverridden() async throws {
        let chat = try await conversation()
        try await store.setOMEMOEnabled(conversationId: chat.id!, false)
        _ = try await store.ingest(incoming("m1", encrypted: true))
        let after = try await conversation()
        XCTAssertFalse(after.omemoEnabled)
        XCTAssertTrue(after.omemoPinned)
        let changed = try await store.enableOMEMOIfUndecided(conversationId: chat.id!)
        XCTAssertFalse(changed)
    }

    func testEnableIfUndecided() async throws {
        let chat = try await conversation()
        let first = try await store.enableOMEMOIfUndecided(conversationId: chat.id!)
        let second = try await store.enableOMEMOIfUndecided(conversationId: chat.id!)
        XCTAssertTrue(first)
        XCTAssertFalse(second, "nothing left to change")
        let after = try await conversation()
        XCTAssertTrue(after.omemoEnabled)
        XCTAssertFalse(after.omemoPinned, "an automatic choice can still be revised")
    }

    func testAutomaticActivationLeavesGroupChatsAloneUnlessAsked() async throws {
        let room = try await store.conversation(accountId: account.id!, jid: "room@conference.example.org", kind: .groupchat)
        let untouched = try await store.enableOMEMOIfUndecided(conversationId: room.id!)
        XCTAssertFalse(untouched)
        let changed = try await store.enableOMEMOIfUndecided(conversationId: room.id!, includingGroups: true)
        XCTAssertTrue(changed)
        try await store.setOMEMOEnabled(conversationId: room.id!, false)
        let overridden = try await store.enableOMEMOIfUndecided(conversationId: room.id!, includingGroups: true)
        XCTAssertFalse(overridden, "the user's choice for a room is kept too")
    }

    func testHasMessageMatchesByArchiveIdOrStanzaIdAndSender() async throws {
        _ = try await store.ingest(incoming("m1", serverId: "S1", encrypted: true))
        let acc = account.id!
        XCTAssertTrue(store.hasMessage(accountId: acc, serverId: "S1", stanzaId: nil, senderJid: "bob@example.org"))
        XCTAssertTrue(store.hasMessage(accountId: acc, serverId: nil, stanzaId: "m1", senderJid: "bob@example.org"))
        XCTAssertFalse(store.hasMessage(accountId: acc, serverId: nil, stanzaId: "m1", senderJid: "carol@example.org"))
        XCTAssertFalse(store.hasMessage(accountId: acc, serverId: "S2", stanzaId: "other", senderJid: "bob@example.org"))
        XCTAssertFalse(store.hasMessage(accountId: acc + 1, serverId: "S1", stanzaId: "m1", senderJid: "bob@example.org"))
    }

    func testFailedSendKeepsItsReasonUntilItIsRetried() async throws {
        let queued = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, myJid: "me@example.org",
            stanzaId: "o1", body: "secret", isEncrypted: true)
        let conversationId = queued.conversationId
        let failed = try await store.updateStatus(
            conversationId: conversationId, stanzaId: "o1", to: .failed, error: "No trusted devices")
        XCTAssertTrue(failed)
        var rows = try await store.messageRows(conversationId: conversationId, myKey: "me@example.org")
        XCTAssertEqual(rows.first?.message.status, .failed)
        XCTAssertEqual(rows.first?.message.sendError, "No trusted devices")

        let retried = try await store.retryFailed(conversationId: conversationId, stanzaId: "o1")
        XCTAssertTrue(retried)
        rows = try await store.messageRows(conversationId: conversationId, myKey: "me@example.org")
        XCTAssertEqual(rows.first?.message.status, .pending)
        XCTAssertNil(rows.first?.message.sendError)
        let again = try await store.retryFailed(conversationId: conversationId, stanzaId: "o1")
        XCTAssertFalse(again, "only failed messages can be retried")
    }

    func testRetryCanSendInTheClearWhenTheUserChoosesTo() async throws {
        let queued = try await store.queueOutgoing(
            accountId: account.id!, conversationJid: "bob@example.org", kind: .chat, myJid: "me@example.org",
            stanzaId: "o2", body: "hello", isEncrypted: true)
        _ = try await store.updateStatus(conversationId: queued.conversationId, stanzaId: "o2", to: .failed, error: "omemo.noKeys")
        let retried = try await store.retryFailed(conversationId: queued.conversationId, stanzaId: "o2", unencrypted: true)
        XCTAssertTrue(retried)
        let rows = try await store.messageRows(conversationId: queued.conversationId, myKey: "me@example.org")
        XCTAssertFalse(rows.first?.message.isEncrypted ?? true)
        XCTAssertEqual(rows.first?.message.status, .pending)
    }
}

final class DecryptedMessageInterpretationTests: XCTestCase {
    func testADecryptedMessageIsStoredAsEncryptedAndReadable() throws {
        let interpreter = MessageInterpreter(accountId: 1, me: JID("me@example.org/phone")!)
        let stanza = InboundMessage(
            id: "m1", type: "chat", from: JID("bob@example.org/laptop"), to: JID("me@example.org/phone"),
            body: "decrypted text", receiptRequested: true, isMarkable: true, isDecrypted: true)
        let events = interpreter.interpret(stanza, origin: .live)
        guard case .message(let incoming, let ack)? = events.first(where: { if case .message = $0 { true } else { false } })
        else { return XCTFail("no message event") }
        XCTAssertEqual(incoming.body, "decrypted text")
        XCTAssertTrue(incoming.isEncrypted)
        XCTAssertFalse(incoming.decryptionFailed)
        XCTAssertTrue(incoming.isMarkable)
        XCTAssertNotNil(ack, "a message we could read is acknowledged")
    }
}
