import Foundation
import MintzoCore

/// Who stands behind each nickname of the rooms we are in, readable from any thread.
///
/// End-to-end encrypted room messages name their sender only by nickname, while the keys belong to the sender's
/// own address, which a room that is not anonymous tells us in each occupant's presence. What was seen is kept in
/// the database, so history of people who have left since can still be read.
final class RoomDirectory: @unchecked Sendable {
    private let store: MintzoCore.ChatStore
    private let accountId: Int64
    private let lock = NSLock()
    /// `[room: [nickname: address]]`
    private var nicknames: [String: [String: String]] = [:]
    /// `[room: addresses]`, as listed by the room's affiliations.
    private var members: [String: Set<String>] = [:]
    private var loaded = false

    init(store: MintzoCore.ChatStore, accountId: Int64) {
        self.store = store
        self.accountId = accountId
    }

    static func normalized(_ jid: String) -> String {
        MintzoCore.JID(jid)?.bare.bareString ?? jid
    }

    /// Loads what earlier sessions saw, without overriding anything seen since.
    func loadStored() async {
        let already = lock.withLock { loaded }
        guard !already else { return }
        guard let stored = try? await store.roomMembers(accountId: accountId) else { return }
        lock.withLock {
            loaded = true
            for (room, entries) in stored {
                nicknames[room, default: [:]].merge(entries) { current, _ in current }
            }
        }
    }

    func realJid(room: String, nickname: String) -> String? {
        lock.withLock { nicknames[Self.normalized(room)]?[nickname] }
    }

    /// Notes the addresses behind the nicknames of the people present in a room, and saves what changed.
    func record(room: String, occupants: [String: String]) {
        let room = Self.normalized(room)
        let changed = lock.withLock { () -> [String: String] in
            var changed: [String: String] = [:]
            for (nickname, jid) in occupants {
                let address = Self.normalized(jid)
                if nicknames[room]?[nickname] != address {
                    nicknames[room, default: [:]][nickname] = address
                    changed[nickname] = address
                }
            }
            return changed
        }
        guard !changed.isEmpty else { return }
        let store = self.store
        let accountId = self.accountId
        Task { try? await store.rememberRoomMembers(accountId: accountId, roomJid: room, members: changed) }
    }

    /// The addresses the room lists as its members, for working out who wrote a message from a device we know.
    func setMembers(_ jids: Set<String>, of room: String) {
        lock.withLock { members[Self.normalized(room)] = Set(jids.map(Self.normalized)) }
    }

    /// Everybody we have heard of in the room: its listed members and the people seen in it.
    func knownMembers(of room: String) -> Set<String> {
        let room = Self.normalized(room)
        return lock.withLock {
            let seen: Set<String> = nicknames[room].map { Set($0.values) } ?? []
            return (members[room] ?? []).union(seen)
        }
    }

    func forget(room: String) {
        let room = Self.normalized(room)
        lock.withLock {
            nicknames[room] = nil
            members[room] = nil
        }
    }
}
