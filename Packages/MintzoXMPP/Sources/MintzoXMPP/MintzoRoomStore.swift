import Foundation
import Martin

/// Keeps Martin's room objects in memory. Martin's `DefaultRoomStore` cannot be created outside the library.
final class MintzoRoomStore: RoomStore {
    typealias Room = RoomBase

    private let lock = NSLock()
    private var rooms = [BareJID: RoomBase]()
    // Martin's room objects take this type for their own locking; it is deprecated but still what `RoomBase` asks for.
    private let dispatcher = QueueDispatcher(label: "MintzoRoomStore")

    func rooms(for context: Context) -> [RoomBase] {
        lock.withLock { Array(rooms.values) }
    }

    func room(for context: Context, with jid: BareJID) -> RoomBase? {
        lock.withLock { rooms[jid] }
    }

    func createRoom(
        for context: Context, with jid: BareJID, nickname: String, password: String?
    ) -> ConversationCreateResult<RoomBase> {
        lock.withLock {
            if let existing = rooms[jid] { return .found(existing) }
            let room = RoomBase(context: context, jid: jid, nickname: nickname, password: password, dispatcher: dispatcher)
            rooms[jid] = room
            return .created(room)
        }
    }

    func close(room: RoomBase) -> Bool {
        lock.withLock { rooms.removeValue(forKey: room.jid) != nil }
    }

    func initialize(context: Context) {}

    func deinitialize(context: Context) {}
}
