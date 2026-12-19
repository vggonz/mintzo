import Foundation
import GRDB

/// Roster subscription state (RFC 6121 §2.1.2.5). `remove` is never stored.
public enum ContactSubscription: String, Codable, Sendable, DatabaseValueConvertible {
    case none
    case to
    case from
    case both

    /// True when we receive the contact's presence.
    public var receivesPresence: Bool { self == .to || self == .both }
}

/// A roster entry (RFC 6121) mirrored from the server.
public struct Contact: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "contact"

    public var accountId: Int64
    public var jid: String
    public var name: String?
    public var subscription: ContactSubscription
    /// A subscription request to this contact is pending.
    public var ask: Bool
    /// JSON-encoded group names, kept as text so the roster round-trips unchanged.
    public var groupsJSON: String
    public var updatedAt: Date

    public var id: String { "\(accountId)/\(jid)" }

    public init(
        accountId: Int64, jid: String, name: String? = nil, subscription: ContactSubscription = .none,
        ask: Bool = false, groups: [String] = [], updatedAt: Date = Date()
    ) {
        self.accountId = accountId
        self.jid = jid
        self.name = name
        self.subscription = subscription
        self.ask = ask
        self.groupsJSON = Self.encode(groups: groups)
        self.updatedAt = updatedAt
    }

    public var groups: [String] {
        guard let data = groupsJSON.data(using: .utf8),
            let decoded = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return decoded
    }

    public var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return jid
    }

    /// The user has a subscription with this contact in either direction (they added them, or accepted them).
    /// Anyone else on the network can still write, but must not ring the phone or have files fetched on their word.
    public var isTrusted: Bool { subscription != .none }

    private static func encode(groups: [String]) -> String {
        guard let data = try? JSONEncoder().encode(groups), let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }
}

extension Array where Element == Contact {
    /// Case- and diacritic-insensitive ordering by display name, then by address.
    public func sortedByName() -> [Contact] {
        sorted { lhs, rhs in
            let order = lhs.displayName.compare(
                rhs.displayName, options: [.caseInsensitive, .diacriticInsensitive])
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.jid < rhs.jid
        }
    }
}

// MARK: Store API

extension ChatStore {
    public func accounts() async throws -> [Account] {
        try await database.writer.read { db in
            try Account.order(Column("id")).fetchAll(db)
        }
    }

    /// Removes the account and, through cascades, all of its conversations, messages and contacts, along with the
    /// previews of the links they contained.
    public func removeAccount(id: Int64) async throws {
        try await database.writer.write { db in
            _ = try Account.deleteOne(db, key: id)
            _ = try LinkPreviewRecord.deleteAll(db)
        }
    }

    public func contactsStream(accountId: Int64) -> AsyncThrowingStream<[Contact], Error> {
        let observation = ValueObservation.tracking { db in
            try Contact.filter(Column("accountId") == accountId).fetchAll(db).sortedByName()
        }
        return Self.stream(observation, in: database.writer)
    }

    public func contacts(accountId: Int64) async throws -> [Contact] {
        try await database.writer.read { db in
            try Contact.filter(Column("accountId") == accountId).fetchAll(db).sortedByName()
        }
    }

    public func contact(accountId: Int64, jid: String) async throws -> Contact? {
        try await database.writer.read { db in
            try Contact.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)
        }
    }

    public func upsertContact(_ contact: Contact) async throws {
        try await database.writer.write { db in
            try contact.save(db)
        }
    }

    // The blocking variants exist for XMPP libraries whose store protocols are synchronous.
    // Call them from a background queue, never from the main thread.

    public func contactsBlocking(accountId: Int64) throws -> [Contact] {
        try database.writer.read { db in
            try Contact.filter(Column("accountId") == accountId).fetchAll(db)
        }
    }

    public func contactBlocking(accountId: Int64, jid: String) throws -> Contact? {
        try database.writer.read { db in
            try Contact.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)
        }
    }

    /// Whether a file may be fetched without asking: it came from the user's own device, from a member of a group
    /// the user is in, or from a trusted contact (`Contact.isTrusted`).
    public func isTrustedSource(of attachment: Attachment) async throws -> Bool {
        try await isTrustedSource(ofMessage: attachment.messageId)
    }

    /// The same rule for anything a message points to, such as a link to preview.
    public func isTrustedSource(ofMessage messageId: Int64) async throws -> Bool {
        try await database.writer.read { db in
            guard let message = try Message.fetchOne(db, key: messageId),
                let conversation = try Conversation.fetchOne(db, key: message.conversationId)
            else { return false }
            if message.direction == .outgoing { return true }
            switch conversation.kind {
            case .groupchat: return true
            case .chat:
                let contact = try Contact
                    .filter(Column("accountId") == conversation.accountId && Column("jid") == conversation.jid)
                    .fetchOne(db)
                return contact?.isTrusted == true
            }
        }
    }

    public func upsertContactBlocking(_ contact: Contact) throws {
        try database.writer.write { db in
            try contact.save(db)
        }
    }

    public func deleteContactBlocking(accountId: Int64, jid: String) throws {
        try database.writer.write { db in
            _ = try Contact.filter(Column("accountId") == accountId && Column("jid") == jid).deleteAll(db)
        }
    }

    public func deleteAllContactsBlocking(accountId: Int64) throws {
        try database.writer.write { db in
            _ = try Contact.filter(Column("accountId") == accountId).deleteAll(db)
        }
    }
}
