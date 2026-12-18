import Foundation
import GRDB

/// Who stood behind each nickname of a room. End-to-end encrypted room messages name their sender only by
/// nickname, and the keys belong to the sender's own address, so the address has to be known to decrypt.
extension ChatStore {
    /// Remembers the address of the people seen in a room, by nickname. A nickname taken over by somebody else is
    /// overwritten.
    public func rememberRoomMembers(
        accountId: Int64, roomJid: String, members: [String: String], now: Date = Date()
    ) async throws {
        guard !members.isEmpty else { return }
        try await database.writer.write { db in
            for (nick, jid) in members {
                try db.execute(
                    sql: """
                        INSERT INTO room_member (accountId, roomJid, nick, realJid, seenAt) VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT (accountId, roomJid, nick) DO UPDATE SET realJid = excluded.realJid, seenAt = excluded.seenAt
                        """,
                    arguments: [accountId, roomJid, nick, jid, now])
            }
        }
    }

    /// Every remembered nickname of every room of the account: `[room: [nickname: address]]`.
    public func roomMembers(accountId: Int64) async throws -> [String: [String: String]] {
        try await database.writer.read { db in
            var result: [String: [String: String]] = [:]
            let rows = try Row.fetchAll(
                db, sql: "SELECT roomJid, nick, realJid FROM room_member WHERE accountId = ?", arguments: [accountId])
            for row in rows {
                let room: String = row["roomJid"]
                let nick: String = row["nick"]
                let jid: String = row["realJid"]
                result[room, default: [:]][nick] = jid
            }
            return result
        }
    }
}
