import Foundation
import GRDB

/// Persistence for the OMEMO (Signal protocol) key material of one account.
///
/// The Signal library asks for keys from whatever thread it happens to run on and expects an answer right away,
/// so this API is synchronous. It must never be called from inside another GRDB transaction.
public struct OMEMOStore: Sendable {
    public let accountId: Int64
    public let ownJid: String
    private let database: MintzoDatabase

    public init(database: MintzoDatabase, accountId: Int64, ownJid: String) {
        self.database = database
        self.accountId = accountId
        self.ownJid = ownJid
    }

    // MARK: Own identity

    public func registrationId() -> UInt32 {
        fetch { db in
            try Int64.fetchOne(db, sql: "SELECT registrationId FROM omemo_account WHERE accountId = ?", arguments: [accountId])
        }.flatMap { UInt32(exactly: $0) } ?? 0
    }

    public func identityKeyPair() -> Data? {
        fetch { db in
            try Data.fetchOne(db, sql: "SELECT identityKeyPair FROM omemo_account WHERE accountId = ?", arguments: [accountId])
        }
    }

    /// Whether the account already has a usable device identity. Unlike `registrationId()`, a database that cannot be
    /// read throws instead of looking like "no identity yet", which would have a caller create a new identity.
    public func hasOwnIdentity() throws -> Bool {
        try database.writer.read { db in try Self.storedOwnIdentity(db, accountId: accountId) != nil }
    }

    /// Stores the device's own identity. An identity that is already stored is never replaced (`wipe()` first to start
    /// over): the result is `true` only when the stored identity is the one given, so a caller that wrongly believes
    /// there is none cannot lose the keys its sessions and published bundle depend on.
    @discardableResult
    public func saveOwnIdentity(registrationId: UInt32, keyPair: Data, publicKey: Data) -> Bool {
        write { db in
            if let stored = try Self.storedOwnIdentity(db, accountId: accountId) {
                return stored.registrationId == registrationId && stored.keyPair == keyPair
            }
            // A leftover row that is no use (zero id, empty keys) is the only thing that may be replaced.
            try db.execute(sql: "DELETE FROM omemo_account WHERE accountId = ?", arguments: [accountId])
            try db.execute(
                sql: "INSERT INTO omemo_account (accountId, registrationId, identityKeyPair) VALUES (?, ?, ?)",
                arguments: [accountId, Int64(registrationId), keyPair])
            try db.execute(
                sql: "DELETE FROM omemo_identity WHERE accountId = ? AND isOwn = 1", arguments: [accountId])
            try Self.insertIdentity(
                db, accountId: accountId, name: ownJid, deviceId: Int32(bitPattern: registrationId), publicKey: publicKey,
                status: OMEMOIdentityStatus(trust: .trusted), isOwn: true)
            return true
        } ?? false
    }

    // MARK: Remote identities (trust)

    public func identity(name: String, deviceId: Int32) -> OMEMOIdentity? {
        fetch { db in
            try Row.fetchOne(
                db, sql: Self.identityColumns + " WHERE accountId = ? AND name = ? AND deviceId = ?",
                arguments: [accountId, name, deviceId]
            ).flatMap(Self.identity(from:))
        }
    }

    public func identities(name: String) -> [OMEMOIdentity] {
        read { db in
            try Row.fetchAll(
                db, sql: Self.identityColumns + " WHERE accountId = ? AND name = ? ORDER BY deviceId",
                arguments: [accountId, name]
            ).compactMap(Self.identity(from:))
        } ?? []
    }

    /// Blind trust before verification: a new device key is trusted at first sight, unless the account already has a
    /// verified device (a key we did not verify then needs an explicit decision). The same holds for the devices of
    /// our own account. A device whose key changed, or that claims to be this one, is never taken over silently.
    @discardableResult
    public func saveIdentity(name: String, deviceId: Int32, publicKey: Data) -> Bool {
        write { db in
            if let stored = try Row.fetchOne(
                db, sql: "SELECT publicKey, isOwn FROM omemo_identity WHERE accountId = ? AND name = ? AND deviceId = ?",
                arguments: [accountId, name, deviceId]) {
                let storedKey: Data = stored["publicKey"]
                if storedKey == publicKey { return true }
                guard !(stored["isOwn"] as Bool) else { return false }
                try db.execute(
                    sql: "DELETE FROM omemo_identity WHERE accountId = ? AND name = ? AND deviceId = ?",
                    arguments: [accountId, name, deviceId])
                try Self.insertIdentity(
                    db, accountId: accountId, name: name, deviceId: deviceId, publicKey: publicKey,
                    status: OMEMOIdentityStatus(trust: .undecided), isOwn: false)
                return true
            }
            let hasVerified = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM omemo_identity WHERE accountId = ? AND name = ? AND isOwn = 0 AND status IN (4, 5)",
                arguments: [accountId, name]) ?? 0 > 0
            try Self.insertIdentity(
                db, accountId: accountId, name: name, deviceId: deviceId, publicKey: publicKey,
                status: OMEMOIdentityStatus(trust: hasVerified ? .undecided : .trusted), isOwn: false)
            return true
        } ?? false
    }

    /// `false` when the device is known with a different key, or was marked compromised. A database that cannot be read
    /// answers `false` too: an unreadable record must not pass for "unknown device".
    public func isTrusted(name: String, deviceId: Int32, publicKey: Data) -> Bool {
        let known: OMEMOIdentity?
        do {
            known = try database.writer.read { db in
                try Row.fetchOne(
                    db, sql: Self.identityColumns + " WHERE accountId = ? AND name = ? AND deviceId = ?",
                    arguments: [accountId, name, deviceId]
                ).flatMap(Self.identity(from:))
            }
        } catch {
            return false
        }
        guard let known else { return true }
        return known.publicKey == publicKey && known.status.trust != .compromised
    }

    @discardableResult
    public func setStatus(_ status: OMEMOIdentityStatus, name: String, deviceId: Int32) -> Bool {
        write { db in
            try db.execute(
                sql: "UPDATE omemo_identity SET status = ? WHERE accountId = ? AND name = ? AND deviceId = ?",
                arguments: [status.rawValue, accountId, name, deviceId])
            return db.changesCount > 0
        } ?? false
    }

    @discardableResult
    public func setTrust(_ trust: OMEMOTrust, name: String, deviceId: Int32) -> Bool {
        guard let known = identity(name: name, deviceId: deviceId) else { return false }
        return setStatus(OMEMOIdentityStatus(trust: trust, isActive: known.status.isActive), name: name, deviceId: deviceId)
    }

    @discardableResult
    public func setActive(_ active: Bool, name: String, deviceId: Int32) -> Bool {
        guard let known = identity(name: name, deviceId: deviceId) else { return false }
        return setStatus(OMEMOIdentityStatus(trust: known.status.trust, isActive: active), name: name, deviceId: deviceId)
    }

    // MARK: Device activity

    /// Notes that the device wrote to us at `date`, from `resource`. Only moves forward, so replayed history
    /// can't make a device look older than it is.
    public func recordActivity(name: String, deviceId: Int32, resource: String?, at date: Date) {
        _ = write { db in
            try db.execute(
                sql: """
                    UPDATE omemo_identity SET lastSeenAt = ?, lastResource = COALESCE(?, lastResource)
                    WHERE accountId = ? AND name = ? AND deviceId = ? AND isOwn = 0
                      AND (lastSeenAt IS NULL OR lastSeenAt < ?)
                    """,
                arguments: [date, resource, accountId, name, deviceId, date])
            return true
        }
    }

    /// Forgets a device and its session. The device we are running on can't be forgotten.
    @discardableResult
    public func deleteIdentity(name: String, deviceId: Int32) -> Bool {
        write { db in
            try db.execute(
                sql: "DELETE FROM omemo_identity WHERE accountId = ? AND name = ? AND deviceId = ? AND isOwn = 0",
                arguments: [accountId, name, deviceId])
            let deleted = db.changesCount > 0
            if deleted {
                try db.execute(
                    sql: "DELETE FROM omemo_session WHERE accountId = ? AND name = ? AND deviceId = ?",
                    arguments: [accountId, name, deviceId])
            }
            return deleted
        } ?? false
    }

    // MARK: Sessions

    public func sessionRecord(name: String, deviceId: Int32) -> Data? {
        fetch { db in
            try Data.fetchOne(
                db, sql: "SELECT record FROM omemo_session WHERE accountId = ? AND name = ? AND deviceId = ?",
                arguments: [accountId, name, deviceId])
        }
    }

    @discardableResult
    public func storeSession(_ record: Data, name: String, deviceId: Int32) -> Bool {
        write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO omemo_session (accountId, name, deviceId, record) VALUES (?, ?, ?, ?)",
                arguments: [accountId, name, deviceId, record])
            return true
        } ?? false
    }

    public func containsSession(name: String, deviceId: Int32) -> Bool {
        sessionRecord(name: name, deviceId: deviceId) != nil
    }

    @discardableResult
    public func deleteSession(name: String, deviceId: Int32) -> Bool {
        write { db in
            try db.execute(
                sql: "DELETE FROM omemo_session WHERE accountId = ? AND name = ? AND deviceId = ?",
                arguments: [accountId, name, deviceId])
            return db.changesCount > 0
        } ?? false
    }

    @discardableResult
    public func deleteAllSessions(name: String) -> Bool {
        write { db in
            try db.execute(sql: "DELETE FROM omemo_session WHERE accountId = ? AND name = ?", arguments: [accountId, name])
            return db.changesCount > 0
        } ?? false
    }

    /// Devices we hold a session with. With `activeAndTrusted`, devices we must not encrypt for are left out.
    public func sessionDevices(name: String, activeAndTrusted: Bool) -> [Int32] {
        let filter = activeAndTrusted ? " AND (i.status IS NULL OR i.status IN (2, 4))" : ""
        return read { db in
            try Int32.fetchAll(
                db,
                sql: """
                    SELECT s.deviceId FROM omemo_session s
                    LEFT JOIN omemo_identity i
                      ON i.accountId = s.accountId AND i.name = s.name AND i.deviceId = s.deviceId
                    WHERE s.accountId = ? AND s.name = ?\(filter)
                    ORDER BY s.deviceId
                    """,
                arguments: [accountId, name])
        } ?? []
    }

    // MARK: Pre-keys

    public func currentPreKeyId() -> UInt32 {
        fetch { db in
            try Int64.fetchOne(db, sql: "SELECT MAX(id) FROM omemo_prekey WHERE accountId = ?", arguments: [accountId])
        }.flatMap { UInt32(exactly: $0) } ?? 0
    }

    public func preKey(id: UInt32) -> Data? {
        fetch { db in
            try Data.fetchOne(db, sql: "SELECT record FROM omemo_prekey WHERE accountId = ? AND id = ?", arguments: [accountId, Int64(id)])
        }
    }

    @discardableResult
    public func storePreKey(_ record: Data, id: UInt32) -> Bool {
        write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO omemo_prekey (accountId, id, record) VALUES (?, ?, ?)",
                arguments: [accountId, Int64(id), record])
            return true
        } ?? false
    }

    @discardableResult
    public func deletePreKey(id: UInt32) -> Bool {
        write { db in
            try db.execute(sql: "DELETE FROM omemo_prekey WHERE accountId = ? AND id = ?", arguments: [accountId, Int64(id)])
            return db.changesCount > 0
        } ?? false
    }

    public func signedPreKeyCount() -> Int {
        fetch { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM omemo_signed_prekey WHERE accountId = ?", arguments: [accountId])
        } ?? 0
    }

    public func signedPreKey(id: UInt32) -> Data? {
        fetch { db in
            try Data.fetchOne(
                db, sql: "SELECT record FROM omemo_signed_prekey WHERE accountId = ? AND id = ?", arguments: [accountId, Int64(id)])
        }
    }

    @discardableResult
    public func storeSignedPreKey(_ record: Data, id: UInt32) -> Bool {
        write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO omemo_signed_prekey (accountId, id, record) VALUES (?, ?, ?)",
                arguments: [accountId, Int64(id), record])
            return true
        } ?? false
    }

    @discardableResult
    public func deleteSignedPreKey(id: UInt32) -> Bool {
        write { db in
            try db.execute(
                sql: "DELETE FROM omemo_signed_prekey WHERE accountId = ? AND id = ?", arguments: [accountId, Int64(id)])
            return db.changesCount > 0
        } ?? false
    }

    /// Forgets every key, e.g. to start over with a new device identity.
    public func wipe() {
        _ = write { db in
            for table in ["omemo_session", "omemo_prekey", "omemo_signed_prekey", "omemo_identity", "omemo_account"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE accountId = ?", arguments: [accountId])
            }
            return true
        }
    }

    // MARK: Helpers

    private static let identityColumns =
        "SELECT name, deviceId, publicKey, status, isOwn, createdAt, lastSeenAt, lastResource FROM omemo_identity"

    private static func identity(from row: Row) -> OMEMOIdentity? {
        guard let status = OMEMOIdentityStatus(rawValue: row["status"]) else { return nil }
        return OMEMOIdentity(
            name: row["name"], deviceId: row["deviceId"], publicKey: row["publicKey"], status: status, isOwn: row["isOwn"],
            firstSeenAt: row["createdAt"], lastSeenAt: row["lastSeenAt"], lastResource: row["lastResource"])
    }

    /// Callers make sure the row is absent: an existing identity must never be replaced by accident.
    private static func insertIdentity(
        _ db: Database, accountId: Int64, name: String, deviceId: Int32, publicKey: Data,
        status: OMEMOIdentityStatus, isOwn: Bool
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO omemo_identity (accountId, name, deviceId, publicKey, status, isOwn, createdAt)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [accountId, name, deviceId, publicKey, status.rawValue, isOwn, Date()])
    }

    /// The stored device identity, or `nil` when there is none or what is stored is of no use.
    private static func storedOwnIdentity(_ db: Database, accountId: Int64) throws -> (registrationId: UInt32, keyPair: Data)? {
        guard let row = try Row.fetchOne(
            db, sql: "SELECT registrationId, identityKeyPair FROM omemo_account WHERE accountId = ?", arguments: [accountId])
        else { return nil }
        let keyPair: Data = row["identityKeyPair"]
        guard let registrationId = UInt32(exactly: row["registrationId"] as Int64), registrationId != 0, !keyPair.isEmpty else {
            return nil
        }
        return (registrationId, keyPair)
    }

    private func fetch<T>(_ body: (Database) throws -> T?) -> T? {
        try? database.writer.read(body)
    }

    private func read<T>(_ body: (Database) throws -> T) -> T? {
        try? database.writer.read(body)
    }

    private func write<T>(_ body: (Database) throws -> T) -> T? {
        try? database.writer.write(body)
    }
}
