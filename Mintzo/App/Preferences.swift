import Foundation
import MintzoCore

/// User defaults shared between Settings (`@AppStorage`) and the model.
enum Preferences {
    static let readMarkersKey = "sendReadMarkers"
    static let typingStateKey = "sendTypingState"
    static let omemoByDefaultKey = SharedSettings.omemoByDefaultKey
    static let notificationPreviewsKey = SharedSettings.notificationPreviewsKey
    static let sharesLocalTimeKey = "shareLocalTime"
    static let pushNotificationsKey = "pushNotifications"
    static let linkPreviewsKey = "linkPreviews"
    static let sharesLastSeenKey = "shareLastSeen"
    /// The reaction palette as saved by `ReactionPalette.encoded` (read with `ReactionPalette(encoded:)`).
    static let reactionPaletteKey = "reactionPalette"
    /// How the chat lays out its messages (`ChatListMode`); a choice in Diagnostics while the ways are compared.
    static let chatListModeKey = "chatListMode"
    private static let ownStatusKey = "ownStatus"

    static var sendsReadMarkers: Bool { bool(readMarkersKey) }
    static var sendsTypingState: Bool { bool(typingStateKey) }
    static var usesOMEMOByDefault: Bool { bool(omemoByDefaultKey) }
    static var showsNotificationPreviews: Bool { bool(notificationPreviewsKey, fallback: false) }
    /// Whether the server may wake this device for new messages while the app is closed.
    static var usesPush: Bool { bool(pushNotificationsKey) }
    /// Off until the user allows it: a contact learns the time zone we are in.
    static var sharesLocalTime: Bool { UserDefaults.standard.bool(forKey: sharesLocalTimeKey) }
    /// Off until the user allows it: contacts learn since when we have been away from the app.
    static var sharesLastSeen: Bool { UserDefaults.standard.bool(forKey: sharesLastSeenKey) }
    /// Off until the user allows it: showing a preview means this device contacts the site a message links to.
    static var showsLinkPreviews: Bool { UserDefaults.standard.bool(forKey: linkPreviewsKey) }

    /// The status shown to contacts, kept across launches.
    static var ownStatus: OwnStatus {
        get {
            UserDefaults.standard.data(forKey: ownStatusKey).flatMap { try? JSONDecoder().decode(OwnStatus.self, from: $0) }
                ?? OwnStatus()
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: ownStatusKey)
        }
    }

    /// The options default to on, like the clients Mintzo talks to, except the ones that name another default.
    private static func bool(_ key: String, fallback: Bool = true) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
    }
}

/// How a chat lays out its messages. A temporary choice in Diagnostics while the ways are compared on a device.
enum ChatListMode: String, CaseIterable, Identifiable {
    /// Rows are built as they come into view and their heights guessed until then (how the chat was).
    case lazy
    /// Every loaded row is built at once, so every height is exact.
    case full
    /// A list of UIKit that measures each row before showing it.
    case uikit

    var id: String { rawValue }
}
