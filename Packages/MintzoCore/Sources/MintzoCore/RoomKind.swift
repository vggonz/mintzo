import Foundation
import GRDB

/// What a group chat room is for. The two kinds share the protocol and differ in how they are set up.
public enum RoomKind: String, Codable, Sendable, DatabaseValueConvertible {
    /// Private: only members who were invited can enter, everybody sees each other's address and the room is not
    /// listed. Messages can be end-to-end encrypted.
    case group
    /// Public: anybody can enter, it is listed in the service's directory, and ordinary occupants do not see each
    /// other's address.
    case channel

    /// The kind of a room from what it announces about itself. A room is a channel when anyone can enter and it is
    /// listed; any other room, including an open one nobody can find, is a group.
    public static func classify(isMembersOnly: Bool, isListed: Bool) -> RoomKind {
        !isMembersOnly && isListed ? .channel : .group
    }
}

/// The part of the chat list the user is looking at.
public enum ConversationFilter: String, CaseIterable, Sendable, Identifiable {
    case all
    case chats
    case groups
    case channels

    public var id: String { rawValue }

    /// Whether a conversation of this kind belongs in the part. `roomKind` is what is known about a room, `nil` while
    /// it has not been asked; such a room counts as a group.
    public func includes(_ kind: ConversationKind, roomKind: RoomKind?) -> Bool {
        switch self {
        case .all: true
        case .chats: kind == .chat
        case .groups: kind == .groupchat && roomKind != .channel
        case .channels: kind == .groupchat && roomKind == .channel
        }
    }
}
