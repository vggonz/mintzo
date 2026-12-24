import MintzoCore
import SwiftUI

extension AccountFailure {
    /// What went wrong, in words for the person who tried to change something about their account or profile.
    var localizedText: String {
        switch self {
        case .notOffered: String(localized: "This server doesn't offer that.")
        case .usernameTaken: String(localized: "That username is already taken.")
        case .invalidInput: String(localized: "The server didn't accept that. Check what you typed.")
        case .notAllowed: String(localized: "The server doesn't allow this.")
        case .needsRecentLogin: String(localized: "The server wants you to sign in again before doing this.")
        case .timedOut: String(localized: "The server didn't answer in time.")
        case .unconfirmed:
            String(localized: "The server didn't confirm it. Nothing was removed from this device; check your connection and try again.")
        case .unreachable: String(localized: "Couldn't reach the server. Check your connection.")
        case .certificateRejected: String(localized: "The server's certificate isn't trusted.")
        case .other(let text): String(localized: "The server reported an error: \(text)")
        }
    }
}

/// Text for any error raised while working with the account or profile.
func accountErrorText(_ error: Error) -> String {
    (error as? AccountFailure)?.localizedText ?? error.localizedDescription
}

extension LoginAddressError {
    /// What is wrong with an address that was typed, in words for the person who typed it.
    var localizedText: String {
        switch self {
        case .empty: String(localized: "Enter your XMPP address.")
        case .missingUser: String(localized: "The address must look like user@server.")
        case .invalid: String(localized: "That doesn't look like a valid address.")
        }
    }
}

/// Text for an address that can't be used to start a chat or add a contact. Only a missing user part has its own
/// sentence; anything else, including an address that is just a prefix, reads as invalid.
func addressErrorText(_ error: Error) -> String {
    let reason: LoginAddressError = (error as? LoginAddressError) == .missingUser ? .missingUser : .invalid
    return reason.localizedText
}

extension Availability {
    var localizedText: String {
        switch self {
        case .available: String(localized: "Available")
        case .away: String(localized: "Away")
        case .doNotDisturb: String(localized: "Do not disturb")
        }
    }

    var color: Color {
        switch self {
        case .available: .green
        case .away: .orange
        case .doNotDisturb: .red
        }
    }

    var symbol: String {
        switch self {
        case .available: "circle.fill"
        case .away: "moon.fill"
        case .doNotDisturb: "minus.circle.fill"
        }
    }
}

extension ContactPresence {
    /// The status message, or the availability when it isn't plain "available"; `nil` when there is nothing to add.
    var summary: String? {
        if let status { return status }
        return availability == .available ? nil : availability.localizedText
    }

    /// "Last seen 5 minutes ago" for a contact who shares since when they have been away from their app; `nil` otherwise.
    func lastSeenText(now: Date) -> String? {
        guard let idleSince else { return nil }
        if now.timeIntervalSince(idleSince) < 60 { return String(localized: "Last seen just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        let relative = formatter.localizedString(for: idleSince, relativeTo: now)
        return String(localized: "Last seen \(relative)")
    }
}

extension ArchivePolicy {
    var localizedText: String {
        switch self {
        case .always: String(localized: "Everything")
        case .contacts: String(localized: "Only my contacts")
        case .never: String(localized: "Nothing")
        }
    }
}
