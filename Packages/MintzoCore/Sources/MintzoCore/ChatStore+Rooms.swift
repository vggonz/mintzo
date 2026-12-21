import Foundation
import GRDB

/// A group chat (XEP-0045 room) we take part in.
public struct RoomRecord: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "room"

    public var accountId: Int64
    public var jid: String
    public var nickname: String
    public var password: String?
    public var name: String?
    /// Rejoin automatically whenever the connection comes up.
    public var autojoin: Bool
    /// The room is stored in the server-side bookmarks (XEP-0402), so the user's other clients know it.
    public var isBookmarked: Bool
    public var createdAt: Date
    /// What the room said it is, once it was asked; `nil` until then.
    public var kind: RoomKind?

    public var id: String { "\(accountId)/\(jid)" }

    public init(
        accountId: Int64, jid: String, nickname: String, password: String? = nil, name: String? = nil,
        autojoin: Bool = true, isBookmarked: Bool = false, createdAt: Date = Date(), kind: RoomKind? = nil
    ) {
        self.accountId = accountId
        self.jid = jid
        self.nickname = nickname
        self.password = password
        self.name = name
        self.autojoin = autojoin
        self.isBookmarked = isBookmarked
        self.createdAt = createdAt
        self.kind = kind
    }

    /// What the user sees when the room has no name: the local part of its address.
    public var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return fallbackName
    }

    fileprivate var fallbackName: String { JID(jid)?.local ?? jid }
}

/// An invitation to a room that the user has not answered yet.
public struct RoomInvitation: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "room_invitation"

    public var accountId: Int64
    public var roomJid: String
    public var inviter: String?
    public var reason: String?
    public var password: String?
    public var receivedAt: Date

    public var id: String { "\(accountId)/\(roomJid)" }

    public init(
        accountId: Int64, roomJid: String, inviter: String? = nil, reason: String? = nil,
        password: String? = nil, receivedAt: Date = Date()
    ) {
        self.accountId = accountId
        self.roomJid = roomJid
        self.inviter = inviter
        self.reason = reason
        self.password = password
        self.receivedAt = receivedAt
    }
}

/// A server-side bookmark (XEP-0402) in a form independent of the XML.
public struct RoomBookmark: Sendable, Equatable {
    public var jid: String
    public var name: String?
    public var nickname: String?
    public var password: String?
    public var autojoin: Bool

    public init(jid: String, name: String? = nil, nickname: String? = nil, password: String? = nil, autojoin: Bool = false) {
        self.jid = jid
        self.name = name
        self.nickname = nickname
        self.password = password
        self.autojoin = autojoin
    }
}

/// What a bookmark synchronisation changed, so the caller can join and leave rooms accordingly.
public struct BookmarkSyncResult: Sendable, Equatable {
    /// Rooms that should be joined now (bookmarked with `autojoin`).
    public var toJoin: [RoomRecord]
    /// Rooms whose bookmark was removed elsewhere; they are gone from the store and should be left.
    public var removed: [RoomRecord]

    public init(toJoin: [RoomRecord] = [], removed: [RoomRecord] = []) {
        self.toJoin = toJoin
        self.removed = removed
    }
}

extension ChatStore {
    // MARK: Rooms

    public func rooms(accountId: Int64) async throws -> [RoomRecord] {
        try await database.writer.read { db in
            try RoomRecord.filter(Column("accountId") == accountId).order(Column("createdAt")).fetchAll(db)
        }
    }

    public func room(accountId: Int64, jid: String) async throws -> RoomRecord? {
        try await database.writer.read { db in
            try RoomRecord.filter(Column("accountId") == accountId && Column("jid") == jid).fetchOne(db)
        }
    }

    public func roomsStream(accountId: Int64) -> AsyncThrowingStream<[RoomRecord], Error> {
        let observation = ValueObservation.tracking { db in
            try RoomRecord.filter(Column("accountId") == accountId).order(Column("createdAt")).fetchAll(db)
        }
        return Self.stream(observation, in: database.writer)
    }

    /// The nickname we use in each room, by room address.
    public func roomNicknames(accountId: Int64) async throws -> [String: String] {
        try await database.writer.read { db in
            let rooms = try RoomRecord.filter(Column("accountId") == accountId).fetchAll(db)
            return Dictionary(rooms.map { ($0.jid, $0.nickname) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// Stores or updates a room and makes sure it has a conversation to show.
    public func saveRoom(_ room: RoomRecord) async throws {
        try await database.writer.write { db in
            try room.save(db)
            try Self.ensureRoomConversation(db, room: room)
        }
    }

    /// Remembers what kind of room it is, as the room announced it.
    public func setRoomKind(accountId: Int64, jid: String, _ kind: RoomKind) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE room SET kind = ? WHERE accountId = ? AND jid = ? AND kind IS NOT ?",
                arguments: [kind, accountId, jid, kind])
        }
    }

    /// Forgets a room. With `deleteHistory` the conversation and its messages go too.
    public func deleteRoom(accountId: Int64, jid: String, deleteHistory: Bool) async throws {
        try await database.writer.write { db in
            try db.execute(sql: "DELETE FROM room WHERE accountId = ? AND jid = ?", arguments: [accountId, jid])
            try db.execute(sql: "DELETE FROM room_member WHERE accountId = ? AND roomJid = ?", arguments: [accountId, jid])
            if deleteHistory {
                try db.execute(sql: "DELETE FROM conversation WHERE accountId = ? AND jid = ?", arguments: [accountId, jid])
            }
        }
    }

    public func setRoomSubject(accountId: Int64, jid: String, _ subject: String?) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE conversation SET subject = ? WHERE accountId = ? AND jid = ?",
                arguments: [subject, accountId, jid])
        }
    }

    /// Archive id of the newest stored message of the conversation, where catching up on a room's history starts.
    public func newestArchiveId(accountId: Int64, conversationJid: String) async throws -> String? {
        try await database.writer.read { db in
            try String.fetchOne(db, sql: """
                SELECT message.serverId FROM message
                JOIN conversation ON conversation.id = message.conversationId
                WHERE conversation.accountId = ? AND conversation.jid = ? AND message.serverId IS NOT NULL
                ORDER BY message.sentAt DESC, message.id DESC LIMIT 1
                """, arguments: [accountId, conversationJid])
        }
    }

    /// Time of the newest stored message, for rooms that have no archive to catch up from.
    public func newestMessageDate(accountId: Int64, conversationJid: String) async throws -> Date? {
        try await database.writer.read { db in
            try Date.fetchOne(db, sql: """
                SELECT MAX(message.sentAt) FROM message
                JOIN conversation ON conversation.id = message.conversationId
                WHERE conversation.accountId = ? AND conversation.jid = ?
                """, arguments: [accountId, conversationJid])
        }
    }

    /// Merges bookmarks from the server. `isFullList` means `bookmarks` is everything the server has, so bookmarked
    /// rooms missing from it were removed on another device. Otherwise it is a change notification, and `removed`
    /// names the bookmarks that were retracted.
    public func syncBookmarks(
        accountId: Int64, bookmarks: [RoomBookmark], isFullList: Bool, retracted: [String] = [],
        defaultNickname: String, now: Date = Date()
    ) async throws -> BookmarkSyncResult {
        try await database.writer.write { db in
            var result = BookmarkSyncResult()
            let existing = Dictionary(
                try RoomRecord.filter(Column("accountId") == accountId).fetchAll(db).map { ($0.jid, $0) },
                uniquingKeysWith: { first, _ in first })

            for bookmark in bookmarks {
                guard let jid = JID(bookmark.jid)?.bare, jid.local != nil else { continue }
                var room = existing[jid.bareString] ?? RoomRecord(
                    accountId: accountId, jid: jid.bareString,
                    nickname: bookmark.nickname ?? defaultNickname, createdAt: now)
                let wasJoinable = existing[jid.bareString]?.autojoin == true
                // The bookmark's name is a label its author chose, often the channel's name or an old one. It only fills
                // in a room that has no name yet: the name the room announces when joining must not be replaced by it on
                // every reconnect, nor wiped when the bookmark has none.
                if let name = bookmark.name, !name.trimmingCharacters(in: .whitespaces).isEmpty,
                    room.name?.trimmingCharacters(in: .whitespaces).isEmpty ?? true {
                    room.name = name
                }
                room.autojoin = bookmark.autojoin
                room.isBookmarked = true
                if let nickname = bookmark.nickname, !nickname.isEmpty { room.nickname = nickname }
                room.password = bookmark.password
                try room.save(db)
                try Self.ensureRoomConversation(db, room: room, keepingTitle: true)
                if room.autojoin, !wasJoinable { result.toJoin.append(room) }
            }

            var gone = Set(retracted)
            if isFullList {
                let listed = Set(bookmarks.compactMap { JID($0.jid)?.bare.bareString })
                for room in existing.values where room.isBookmarked && !listed.contains(room.jid) { gone.insert(room.jid) }
            }
            for jid in gone {
                guard let room = existing[jid] else { continue }
                try db.execute(sql: "DELETE FROM room WHERE accountId = ? AND jid = ?", arguments: [accountId, jid])
                try db.execute(sql: "DELETE FROM room_member WHERE accountId = ? AND roomJid = ?", arguments: [accountId, jid])
                result.removed.append(room)
            }
            return result
        }
    }

    // MARK: Invitations

    public func saveInvitation(_ invitation: RoomInvitation) async throws {
        try await database.writer.write { db in
            let alreadyMember = try RoomRecord
                .filter(Column("accountId") == invitation.accountId && Column("jid") == invitation.roomJid)
                .fetchCount(db) > 0
            if !alreadyMember { try invitation.save(db) }
        }
    }

    public func removeInvitation(accountId: Int64, roomJid: String) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "DELETE FROM room_invitation WHERE accountId = ? AND roomJid = ?", arguments: [accountId, roomJid])
        }
    }

    public func invitations(accountId: Int64) async throws -> [RoomInvitation] {
        try await database.writer.read { db in
            try RoomInvitation.filter(Column("accountId") == accountId).order(Column("receivedAt").desc).fetchAll(db)
        }
    }

    public func invitationsStream(accountId: Int64) -> AsyncThrowingStream<[RoomInvitation], Error> {
        let observation = ValueObservation.tracking { db in
            try RoomInvitation.filter(Column("accountId") == accountId).order(Column("receivedAt").desc).fetchAll(db)
        }
        return Self.stream(observation, in: database.writer)
    }

    // MARK: Internals

    /// Makes sure the room has a conversation. The room's name becomes its title, unless `keepingTitle` (the name came
    /// from a source that must not override a title the conversation already has): then only a missing title, or one
    /// that is just the room's address, is replaced.
    private static func ensureRoomConversation(_ db: Database, room: RoomRecord, keepingTitle: Bool = false) throws {
        var conversation = try upsertConversation(
            db, accountId: room.accountId, jid: room.jid, kind: .groupchat, title: keepingTitle ? nil : room.name)
        let isPlaceholder = conversation.title.map {
            $0.isEmpty || (keepingTitle && ($0 == room.fallbackName || $0 == room.jid))
        } ?? true
        if isPlaceholder, conversation.title != room.displayName {
            conversation.title = room.displayName
            try conversation.update(db)
        }
    }
}
