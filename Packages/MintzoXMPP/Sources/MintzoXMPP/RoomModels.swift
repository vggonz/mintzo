import Foundation
import MintzoCore

/// Where we stand in a room (XEP-0045) during this connection.
public enum RoomPhase: Sendable, Equatable {
    /// Not in the room: never joined on this connection, left, or removed.
    case idle
    case joining
    case joined
    /// The server refused or the room went away.
    case failed(RoomJoinFailure)
}

/// Why joining a room did not work. The UI maps each case to text and, where it helps, to a way forward.
public enum RoomJoinFailure: Sendable, Equatable {
    /// Another occupant already uses the nickname.
    case nicknameConflict
    /// The room needs a password, or the one given is wrong.
    case passwordRequired
    case banned
    case membersOnly
    case roomFull
    case notFound
    case timeout
    case offline
    case destroyed
    case other(String)
}

public enum RoomRole: String, Sendable, Equatable {
    case moderator
    case participant
    case visitor
    case none
}

public enum RoomAffiliation: String, Sendable, Equatable {
    case owner
    case admin
    case member
    case none
    case outcast

    public var canInvite: Bool { self != .none && self != .outcast }

    public var rank: RoomRank {
        switch self {
        case .owner: .owner
        case .admin: .admin
        case .member: .member
        case .none: .none
        case .outcast: .banned
        }
    }
}

/// A person the room remembers by address, whether or not they are in it now.
public struct RoomMember: Sendable, Equatable, Identifiable {
    public var jid: String
    public var affiliation: RoomAffiliation
    /// The nickname the person last used, when the room says.
    public var nickname: String?

    public var id: String { jid }

    public init(jid: String, affiliation: RoomAffiliation, nickname: String? = nil) {
        self.jid = jid
        self.affiliation = affiliation
        self.nickname = nickname
    }
}

/// A person currently in a room.
public struct RoomOccupant: Sendable, Equatable, Identifiable {
    public var nickname: String
    public var role: RoomRole
    public var affiliation: RoomAffiliation
    /// The person's own address, which only rooms that are not anonymous reveal (and only to some roles).
    public var realJid: String?

    public var id: String { nickname }
}

/// What the room says about itself (service discovery, XEP-0030) and which of our features it can serve.
public struct RoomFeatures: Sendable, Equatable {
    public var name: String?
    /// The archive protocol the room speaks (XEP-0313), if any.
    public var archiveVersion: String?
    public var isMembersOnly = false
    public var isNonAnonymous = false
    public var isPasswordProtected = false
    public var isPersistent = false
    /// The room is listed in its service's directory.
    public var isListed = false
    /// The room answered service discovery, so the flags above are what it really says and not just a guess.
    public var isDiscovered = false
    /// The room lets moderators take down other people's messages (XEP-0425).
    public var supportsModeration = false
    /// The identifiers of the room's picture, as it advertises them (XEP-0486); empty when it has none.
    public var avatarHashes: [String] = []

    public var supportsArchive: Bool { archiveVersion != nil }

    /// Whether the room is a private group or an open channel, from what it announces.
    public var kind: RoomKind { RoomKind.classify(isMembersOnly: isMembersOnly, isListed: isListed) }

    public init(
        name: String? = nil, archiveVersion: String? = nil, isMembersOnly: Bool = false, isNonAnonymous: Bool = false,
        isPasswordProtected: Bool = false, isPersistent: Bool = false, isListed: Bool = false, isDiscovered: Bool = false,
        supportsModeration: Bool = false, avatarHashes: [String] = []
    ) {
        self.name = name
        self.archiveVersion = archiveVersion
        self.isMembersOnly = isMembersOnly
        self.isNonAnonymous = isNonAnonymous
        self.isPasswordProtected = isPasswordProtected
        self.isPersistent = isPersistent
        self.isListed = isListed
        self.isDiscovered = isDiscovered
        self.supportsModeration = supportsModeration
        self.avatarHashes = avatarHashes
    }
}

/// Live state of one room: whether we are in it, who else is, and what it offers.
public struct RoomInfo: Sendable, Equatable {
    public var phase: RoomPhase = .idle
    public var nickname: String?
    public var occupants: [RoomOccupant] = []
    public var features = RoomFeatures()
    /// People the last encrypted message to this room could not be written for (addresses), who cannot read it.
    public var encryptionGaps: [String] = []

    public init() {}

    public var isJoined: Bool { phase == .joined }

    /// Our own entry in the occupant list.
    public var me: RoomOccupant? {
        guard let nickname else { return nil }
        return occupants.first { $0.nickname == nickname }
    }

    /// Whether we may take down other people's messages here: the room offers it and we are a moderator.
    public var canModerate: Bool {
        isJoined && features.supportsModeration && me?.role == .moderator
    }

    /// Our standing in the room, from our own entry in the occupant list.
    public var rank: RoomRank { me?.affiliation.rank ?? RoomRank.none }

    /// Whether we may change the room's settings or close it: only its owners may.
    public var canConfigure: Bool { isJoined && rank == .owner }

    /// Whether we may add, promote or ban people: owners and admins may.
    public var canManageMembers: Bool { isJoined && rank >= .admin }

    /// Whether we may remove somebody from the room for now: moderators may.
    public var canRemoveOccupants: Bool { isJoined && me?.role == .moderator }

    /// Whether this occupant list lets us invite people. Open rooms accept anyone's invitation; members-only
    /// rooms accept those of members.
    public var canInvite: Bool {
        guard isJoined else { return false }
        return features.isMembersOnly ? (me?.affiliation.canInvite ?? false) : true
    }
}

public enum RoomJoinOutcome: Sendable, Equatable {
    case joined
    /// The room did not exist and now does, locked until its owner configures it.
    case created
}

/// A server component that hosts rooms.
public struct MUCService: Sendable, Equatable {
    public var jid: String
    public var name: String?
}

public enum RoomError: LocalizedError, Equatable {
    case invalidAddress
    /// A room asked for under a chosen address already exists.
    case addressTaken
    case invalidNickname
    case offline
    case noRoomService
    case notJoined
    case joinFailed(RoomJoinFailure)
    case notAllowed
    /// A service to browse does not exist, or did not answer.
    case serviceNotFound
    /// A service does not list its rooms.
    case listingNotAvailable
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress: return "This is not a valid group address."
        case .addressTaken: return "That address is already in use."
        case .invalidNickname: return "Choose a nickname."
        case .offline: return "You are offline."
        case .noRoomService: return "The server does not offer group chats."
        case .notJoined: return "You are not in this group."
        case .joinFailed(let failure): return "Could not join the group (\(failure))."
        case .notAllowed: return "You are not allowed to do this in this group."
        case .serviceNotFound: return "The group service does not exist or did not answer."
        case .listingNotAvailable: return "The group service does not list its groups."
        case .failed(let message): return message
        }
    }
}
