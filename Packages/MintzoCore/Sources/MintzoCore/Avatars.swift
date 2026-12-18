import Foundation
import GRDB

/// The picture a person published for themselves (XEP-0084). Only the identifier is stored here; the image lives in a
/// file named after it, so the same picture used by several people is kept once.
public struct AvatarRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "avatar"

    public var accountId: Int64
    public var jid: String
    public var hash: String
    public var updatedAt: Date

    public init(accountId: Int64, jid: String, hash: String, updatedAt: Date = Date()) {
        self.accountId = accountId
        self.jid = jid
        self.hash = hash
        self.updatedAt = updatedAt
    }
}

public enum AvatarHash {
    /// Avatar identifiers are the SHA-1 of the image, in lowercase hexadecimal. Anything else is rejected, so an
    /// identifier chosen by a contact can never be used as a path.
    public static func isValid(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}

extension ChatStore {
    /// Records the picture of `jid` and returns the identifier it replaced, if any.
    @discardableResult
    public func setAvatar(accountId: Int64, jid: String, hash: String) async throws -> String? {
        try await database.writer.write { db in
            let previous = try AvatarRecord.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)?.hash
            try AvatarRecord(accountId: accountId, jid: jid, hash: hash).save(db)
            return previous
        }
    }

    /// Forgets the picture of `jid` and returns the identifier it had, if any.
    @discardableResult
    public func removeAvatar(accountId: Int64, jid: String) async throws -> String? {
        try await database.writer.write { db in
            let previous = try AvatarRecord.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)?.hash
            _ = try AvatarRecord.filter(Column("accountId") == accountId && Column("jid") == jid).deleteAll(db)
            return previous
        }
    }

    public func avatar(accountId: Int64, jid: String) async throws -> AvatarRecord? {
        try await database.writer.read { db in
            try AvatarRecord.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)
        }
    }

    public func avatars(accountId: Int64) async throws -> [AvatarRecord] {
        try await database.writer.read { db in try AvatarRecord.filter(Column("accountId") == accountId).fetchAll(db) }
    }

    public func avatarsStream(accountId: Int64) -> AsyncThrowingStream<[AvatarRecord], Error> {
        let observation = ValueObservation.tracking { db in
            try AvatarRecord.filter(Column("accountId") == accountId).fetchAll(db)
        }
        return Self.stream(observation, in: database.writer)
    }

    /// Whether any account still uses the image with this identifier, so its file can be kept.
    public func isAvatarInUse(hash: String) async throws -> Bool {
        try await database.writer.read { db in try AvatarRecord.filter(Column("hash") == hash).fetchCount(db) > 0 }
    }
}
