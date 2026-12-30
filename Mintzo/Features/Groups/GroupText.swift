import MintzoXMPP
import SwiftUI

extension RoomJoinFailure {
    /// What went wrong, in words for the person who tried to join.
    var localizedText: String {
        switch self {
        case .nicknameConflict: return String(localized: "Someone in the group already uses that nickname.")
        case .passwordRequired: return String(localized: "The group needs a password, or the password is wrong.")
        case .banned: return String(localized: "You have been banned from this group.")
        case .membersOnly: return String(localized: "Only members can join this group. Ask for an invitation.")
        case .roomFull: return String(localized: "The group is full or not accepting people right now.")
        case .notFound: return String(localized: "This group doesn't exist.")
        case .timeout: return String(localized: "The group didn't answer in time.")
        case .offline: return String(localized: "You're offline.")
        case .destroyed: return String(localized: "This group was closed.")
        case .other(let reason): return String(localized: "The group could not be joined: \(reason)")
        }
    }
}

/// Text for an error raised while working with groups.
func groupErrorText(_ error: Error) -> String {
    guard let error = error as? RoomError else { return error.localizedDescription }
    switch error {
    case .invalidAddress: return String(localized: "That doesn't look like a group address.")
    case .addressTaken: return String(localized: "That address is already in use.")
    case .invalidNickname: return String(localized: "Choose a nickname.")
    case .offline: return String(localized: "You're offline.")
    case .noRoomService: return String(localized: "This server doesn't offer group chats.")
    case .notJoined: return String(localized: "You're not in this group right now.")
    case .joinFailed(let failure): return failure.localizedText
    case .notAllowed: return String(localized: "You're not allowed to do this in this group.")
    case .serviceNotFound: return String(localized: "That group service doesn't exist or didn't answer.")
    case .listingNotAvailable: return String(localized: "That group service doesn't list its groups.")
    case .failed(let message): return message
    }
}

extension RoomRole {
    var localizedText: String? {
        switch self {
        case .moderator: return String(localized: "Moderator")
        case .participant, .none: return nil
        case .visitor: return String(localized: "Visitor")
        }
    }
}

extension RoomAffiliation {
    var localizedText: String? {
        switch self {
        case .owner: return String(localized: "Owner")
        case .admin: return String(localized: "Admin")
        case .member, .none: return nil
        case .outcast: return String(localized: "Banned")
        }
    }
}
