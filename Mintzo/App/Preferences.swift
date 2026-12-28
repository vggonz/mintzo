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
    static let savesMediaToLibraryKey = "savesMediaToLibrary"
    static let sharesLastSeenKey = "shareLastSeen"
    /// The reaction palette as saved by `ReactionPalette.encoded` (read with `ReactionPalette(encoded:)`).
    static let reactionPaletteKey = "reactionPalette"
    static let notifiesMessagesKey = "notifyMessages"
    static let notifiesMentionsKey = "notifyMentions"
    static let notifiesRepliesKey = "notifyReplies"
    static let notifiesReactionsKey = "notifyReactions"
    private static let ownStatusKey = "ownStatus"

    static var sendsReadMarkers: Bool { bool(readMarkersKey) }
    static var sendsTypingState: Bool { bool(typingStateKey) }
    static var usesOMEMOByDefault: Bool { bool(omemoByDefaultKey) }
    static var showsNotificationPreviews: Bool { bool(notificationPreviewsKey, fallback: false) }
    /// The kinds of alert Settings has switched on, for chats that do not choose their own.
    static var notificationKinds: NotificationKinds {
        var kinds: NotificationKinds = []
        if bool(notifiesMessagesKey) { kinds.insert(.messages) }
        if bool(notifiesMentionsKey) { kinds.insert(.mentions) }
        if bool(notifiesRepliesKey) { kinds.insert(.replies) }
        if bool(notifiesReactionsKey) { kinds.insert(.reactions) }
        return kinds
    }
    /// Whether the server may wake this device for new messages while the app is closed.
    static var usesPush: Bool { bool(pushNotificationsKey) }
    /// Off until the user allows it: a contact learns the time zone we are in.
    static var sharesLocalTime: Bool { UserDefaults.standard.bool(forKey: sharesLocalTimeKey) }
    /// Off until the user allows it: contacts learn since when we have been away from the app.
    static var sharesLastSeen: Bool { UserDefaults.standard.bool(forKey: sharesLastSeenKey) }
    /// Off until the user allows it: showing a preview means this device contacts the site a message links to.
    static var showsLinkPreviews: Bool { UserDefaults.standard.bool(forKey: linkPreviewsKey) }
    /// Off until the user allows it: the photos and videos received are copied to the photo library, out of Mintzo's care.
    static var savesMediaToLibrary: Bool { UserDefaults.standard.bool(forKey: savesMediaToLibraryKey) }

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
