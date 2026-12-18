import Foundation
import GRDB

/// The name a person publishes for themselves: the nickname of their PEP node (XEP-0172) or their vCard. It is only
/// a suggestion, shown when the roster has no name for them.
public struct PeerNameRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "peer_name"

    public var accountId: Int64
    public var jid: String
    public var name: String
    public var updatedAt: Date

    public init(accountId: Int64, jid: String, name: String, updatedAt: Date = Date()) {
        self.accountId = accountId
        self.jid = jid
        self.name = name
        self.updatedAt = updatedAt
    }
}

public enum PeerName {
    public static let maxLength = 64

    /// Cleans a name somebody else chose before it is shown or stored: control and direction-override characters are
    /// dropped, whitespace is collapsed and the length is limited. Returns `nil` when nothing useful remains or the
    /// name is just the address again.
    public static func sanitize(_ raw: String?, jid: String) -> String? {
        guard let raw else { return nil }
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars where !isDirectionControl(scalar) {
            if scalar.properties.generalCategory == .control || scalar.properties.isWhitespace {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        let words = String(scalars).split(separator: " ", omittingEmptySubsequences: true)
        let name = String(words.joined(separator: " ").prefix(maxLength)).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.caseInsensitiveCompare(jid) != .orderedSame else { return nil }
        return name
    }

    /// The first usable candidate, in the order given (nickname before full name).
    public static func choose(_ candidates: [String?], jid: String) -> String? {
        for candidate in candidates {
            if let name = sanitize(candidate, jid: jid) { return name }
        }
        return nil
    }

    /// Bidirectional formatting characters can make a name pretend to be something else.
    private static func isDirectionControl(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: return true
        default: return false
        }
    }
}

/// Who is called what: names from the roster win over the ones people publish for themselves, and a conversation with
/// a person takes the name we know for them.
public struct PeerDirectory: Sendable, Equatable {
    private var names: [String: String] = [:]

    public init(contacts: [Contact] = [], published: [PeerNameRecord] = []) {
        for record in published { names[record.jid] = record.name }
        for contact in contacts {
            if let name = contact.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                names[contact.jid] = name
            }
        }
    }

    public func name(for jid: String) -> String? { names[jid] }

    /// Contacts the roster doesn't name get the name they publish; the roster entry itself is untouched.
    public func resolving(_ contacts: [Contact]) -> [Contact] {
        contacts.map { contact in
            var named = contact
            named.name = name(for: contact.jid)
            return named
        }
        .sortedByName()
    }

    /// One-to-one conversations are titled with the person's name; group titles belong to the group.
    public func resolving(_ conversation: Conversation) -> Conversation {
        guard conversation.kind == .chat, let name = name(for: conversation.jid) else { return conversation }
        var titled = conversation
        titled.title = name
        return titled
    }

    public func resolving(_ items: [ConversationListItem]) -> [ConversationListItem] {
        items.map { item in
            var titled = item
            titled.conversation = resolving(item.conversation)
            return titled
        }
    }
}

extension ChatStore {
    /// Records the published name of `jid` (a name that sanitizes to nothing forgets it). Returns whether the name
    /// changed; confirming the same name only renews its date.
    @discardableResult
    public func setPeerName(accountId: Int64, jid: String, name: String?) async throws -> Bool {
        let clean = PeerName.sanitize(name, jid: jid)
        return try await database.writer.write { db in
            let existing = try PeerNameRecord.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)
            guard let clean else {
                guard existing != nil else { return false }
                _ = try PeerNameRecord.filter(Column("accountId") == accountId && Column("jid") == jid).deleteAll(db)
                return true
            }
            try PeerNameRecord(accountId: accountId, jid: jid, name: clean).save(db)
            return existing?.name != clean
        }
    }

    /// The people we have one-to-one conversations with, as far as there is something in them.
    public func chatPeers(accountId: Int64) async throws -> [String] {
        try await database.writer.read { db in
            try Conversation
                .filter(Column("accountId") == accountId && Column("kind") == ConversationKind.chat.rawValue
                    && Column("lastMessageId") != nil)
                .fetchAll(db).map(\.jid)
        }
    }

    public func peerNames(accountId: Int64) async throws -> [PeerNameRecord] {
        try await database.writer.read { db in try PeerNameRecord.filter(Column("accountId") == accountId).fetchAll(db) }
    }

    public func peerNamesStream(accountId: Int64) -> AsyncThrowingStream<[PeerNameRecord], Error> {
        let observation = ValueObservation.tracking { db in
            try PeerNameRecord.filter(Column("accountId") == accountId).fetchAll(db)
        }
        return Self.stream(observation, in: database.writer)
    }
}
