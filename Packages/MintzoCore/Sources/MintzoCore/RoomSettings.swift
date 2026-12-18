import Foundation

/// The settings of a group chat its owner can change (XEP-0045 room configuration). A `nil` value means the server
/// doesn't offer that setting.
public struct RoomSettings: Sendable, Equatable {
    public var name: String?
    public var description: String?
    /// Only members, who are added by an owner or an admin, may enter.
    public var isMembersOnly: Bool?
    /// The room shows up in the server's room directory.
    public var isListed: Bool?
    /// The room stays when its last occupant leaves.
    public var isPersistent: Bool?
    /// Any occupant may invite people, not just owners and admins.
    public var membersMayInvite: Bool?
    /// Any occupant may change the subject.
    public var membersMayChangeSubject: Bool?
    /// Only people a moderator allows may speak.
    public var isModerated: Bool?
    /// Everybody sees each other's real address, rather than moderators only.
    public var showsAddressesToEveryone: Bool?

    public init(
        name: String? = nil, description: String? = nil, isMembersOnly: Bool? = nil, isListed: Bool? = nil,
        isPersistent: Bool? = nil, membersMayInvite: Bool? = nil, membersMayChangeSubject: Bool? = nil,
        isModerated: Bool? = nil, showsAddressesToEveryone: Bool? = nil
    ) {
        self.name = name
        self.description = description
        self.isMembersOnly = isMembersOnly
        self.isListed = isListed
        self.isPersistent = isPersistent
        self.membersMayInvite = membersMayInvite
        self.membersMayChangeSubject = membersMayChangeSubject
        self.isModerated = isModerated
        self.showsAddressesToEveryone = showsAddressesToEveryone
    }

    /// Whether switching from `old` to this takes away what end-to-end encryption in groups needs: a private room
    /// (members only) that shows who is in it.
    public func breaksEncryption(comparedTo old: RoomSettings) -> Bool {
        let membersOnlyLost = old.isMembersOnly == true && isMembersOnly == false
        let addressesHidden = old.showsAddressesToEveryone == true && showsAddressesToEveryone == false
        return membersOnlyLost || addressesHidden
    }

    /// The name with blanks removed, as the room should keep it.
    public var trimmed: RoomSettings {
        var copy = self
        copy.name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.description = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
    }

    /// A room needs a name to be told apart in lists.
    public var isValid: Bool {
        guard let name else { return true }
        return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// How much a person can do in a room, from least to most: banned, nobody, member, admin, owner.
public enum RoomRank: Int, Sendable, Comparable {
    case banned = -1
    case none = 0
    case member = 1
    case admin = 2
    case owner = 3

    public static func < (lhs: RoomRank, rhs: RoomRank) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Whether somebody of this rank may change the affiliation of someone of `target` rank: owners may change
    /// anyone's; admins only those below them (XEP-0045 §9).
    public func mayChange(_ target: RoomRank) -> Bool {
        switch self {
        case .owner: true
        case .admin: target < .admin
        default: false
        }
    }

    /// Whether a moderator of this rank may remove someone of `target` rank from the room: never somebody at their
    /// own level or above, unless they own the room.
    public func mayRemove(_ target: RoomRank) -> Bool {
        self == .owner || self > target
    }
}
