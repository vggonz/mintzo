import Foundation
import Martin

/// What a room did with a message we sent it: it reflected the message back to us, or answered with an error.
enum RoomEcho: Sendable, Equatable {
    case reflected
    case rejected
}

/// Watches one room for the answer to the messages sent to it. A room confirms a message by sending it back to its
/// sender, so seeing it come back with the id we gave it is the proof that the room took it.
///
/// Read from Martin's queue and polled from the main actor, hence the lock.
final class RoomEchoes: @unchecked Sendable {
    private let lock = NSLock()
    private var room: String?
    private var seen: [String: RoomEcho] = [:]

    /// Only stanzas of this room count.
    func expect(room: String) {
        lock.withLock { self.room = room.lowercased() }
    }

    /// Notes a message stanza. Anything that is not a reflection of ours, or an error from the room, is ignored.
    func consider(_ message: Martin.Message) {
        guard let from = message.from else { return }
        let echo: RoomEcho
        switch message.type {
        case .groupchat?: echo = .reflected
        case .error?: echo = .rejected
        default: return
        }
        let ids = Set([message.id, message.originId].compactMap { $0 }.filter { !$0.isEmpty })
        guard !ids.isEmpty else { return }
        lock.withLock {
            guard let room, from.bareJid.description.lowercased() == room else { return }
            // The ids are random, so a message that comes back with one of ours can only be ours.
            for id in ids where seen[id] == nil { seen[id] = echo }
        }
    }

    func echo(for id: String) -> RoomEcho? {
        lock.withLock { seen[id] }
    }

    /// Waits for the room's answer to `id`, up to `timeout` seconds.
    func wait(for id: String, timeout: TimeInterval) async -> RoomEcho? {
        let end = Date().addingTimeInterval(timeout)
        while !Task.isCancelled, Date() < end {
            if let echo = echo(for: id) { return echo }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return echo(for: id)
    }
}
