import Foundation
import MintzoCore

/// Where the app keeps what it stores, and how that is shared with its extensions.
///
/// With the App Group, the database (OMEMO keys, sessions, messages), downloaded files and avatars live in the group
/// container, so the extension can read and write them. Without it (builds signed without the group, or builds made
/// before the group existed) everything stays in the app's own container and there is no extension.
enum SharedContainer {
    static let groupIdentifier = "group.com.denibol.mintzo"
    private static let directoryName = "Mintzo"

    /// The App Group container; `nil` when this build is not signed with the group.
    static var groupURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier)
    }

    static var isShared: Bool { groupURL != nil }

    private static var legacyDirectory: URL {
        URL.applicationSupportDirectory.appending(path: directoryName, directoryHint: .isDirectory)
    }

    static var directory: URL {
        groupURL?.appending(path: directoryName, directoryHint: .isDirectory) ?? legacyDirectory
    }

    static var databaseURL: URL { directory.appending(path: StorageMigration.databaseFileName) }
    static var attachmentsDirectory: URL { directory.appending(path: "Attachments", directoryHint: .isDirectory) }
    static var avatarsDirectory: URL { directory.appending(path: "Avatars", directoryHint: .isDirectory) }
    /// The lock that orders OMEMO decryption between the two processes.
    static var omemoLockURL: URL { directory.appending(path: "omemo.lock") }
    /// How the app's stream can be resumed while the app sleeps (XEP-0198), for the notification extension.
    static var streamStateURL: URL { directory.appending(path: "stream-state.json") }
    /// The lock of that session: whoever holds it, the app or the notification extension, is the one to use the session.
    static var streamLockURL: URL { directory.appending(path: "stream.lock") }
    /// The lock that decides which process sends the queued messages: the app, or the share extension.
    static var outboxLockURL: URL { directory.appending(path: "outbox.lock") }
    /// What the extension reports about its runs, for Settings → Diagnostics.
    static var extensionLogURL: URL { directory.appending(path: "extension.log") }
    /// The lines of Diagnostics' detailed logging, kept apart so they cannot push the extensions' lines out.
    static var detailLogURL: URL { directory.appending(path: "detail.log") }

    /// Creates the directory that holds everything the app stores, moving the data there from the app's own container
    /// when the group has just been enabled. It is left out of iCloud and Finder backups, because a restore on another
    /// phone would clone this OMEMO device and put its keys outside the protection of the device. The flag covers the
    /// whole tree.
    @discardableResult
    static func prepare() throws -> URL {
        if let groupURL {
            let destination = groupURL.appending(path: directoryName, directoryHint: .isDirectory)
            // A failed move leaves the data where it was, and the app starts without history rather than not at all.
            _ = try? StorageMigration.adopt(legacy: legacyDirectory, into: destination)
        }
        var url = directory
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return url
    }
}

/// The few settings the extensions need, kept in a defaults suite both processes can read.
enum SharedSettings {
    /// The key Settings writes the "show previews" choice to (read back with `Preferences.showsNotificationPreviews`).
    static let notificationPreviewsKey = "notificationPreviews"
    /// The key Settings writes the "encrypt new chats" choice to (read back with `Preferences.usesOMEMOByDefault`).
    static let omemoByDefaultKey = "omemoByDefault"
    /// Where the kinds of alert the user switched on are mirrored, as `NotificationKinds.rawValue`.
    static let notificationKindsKey = "notificationKinds"

    private static var suite: UserDefaults? {
        SharedContainer.isShared ? UserDefaults(suiteName: SharedContainer.groupIdentifier) : nil
    }

    /// Without a value the extension keeps previews off: showing text nobody agreed to show can't be taken back.
    static var showsNotificationPreviews: Bool {
        suite?.object(forKey: notificationPreviewsKey) as? Bool ?? false
    }

    /// Like in the app, new chats are encrypted when possible unless the user turned that off.
    static var usesOMEMOByDefault: Bool {
        suite?.object(forKey: omemoByDefaultKey) as? Bool ?? true
    }

    /// Every kind of alert is on until the user switches one off.
    static var notificationKinds: NotificationKinds {
        (suite?.object(forKey: notificationKindsKey) as? Int).map(NotificationKinds.init(rawValue:)) ?? .all
    }

    /// Copies the choices from where Settings writes them. Called at launch and whenever the app is about to leave.
    static func mirror(showsNotificationPreviews: Bool, usesOMEMOByDefault: Bool, notificationKinds: NotificationKinds) {
        suite?.set(showsNotificationPreviews, forKey: notificationPreviewsKey)
        suite?.set(usesOMEMOByDefault, forKey: omemoByDefaultKey)
        suite?.set(notificationKinds.rawValue, forKey: notificationKindsKey)
    }

    /// The calls the app and the extension have dealt with. Without the shared suite the app's own defaults stand in:
    /// the extension is not installed then, so nobody else needs to see it.
    static var callLedger: CallLedger {
        CallLedger(defaults: suite ?? .standard)
    }

    /// When the app last stored a message live in the background (see `AlertLedger`).
    static var alertLedger: AlertLedger {
        AlertLedger(defaults: suite ?? .standard)
    }

    /// When a run of the notification extension last stored a message.
    static var pushRunLedger: AlertLedger {
        AlertLedger(defaults: suite ?? .standard, key: AlertLedger.extensionKey)
    }

    /// The alerts the notification extension left as the server worded them since the app was last open; the icon
    /// badge counts them on top of the unread messages (see `BadgeLedger`).
    static var badgeLedger: BadgeLedger {
        BadgeLedger(defaults: suite ?? .standard)
    }

    /// The key the extension reports its `MintzoCanSuppress` setting under.
    static let extensionCanSuppressKey = "extensionCanSuppress"

    /// The extension says on every run whether it may drop an alert.
    static func noteExtension(canSuppress: Bool) {
        suite?.set(canSuppress, forKey: extensionCanSuppressKey)
    }

    /// Whether the extension drops the server's alert of a push once what there is to show has been shown (by the app
    /// or by the extension itself). When it cannot (no extension, or no right to drop an alert), the server's alert is
    /// the one that appears and the app must not add a second. Before the extension has run it is assumed able: the
    /// builds that have the shared group have the extension, and they enable dropping.
    static var extensionDropsPushAlerts: Bool {
        guard let suite else { return false }
        return suite.object(forKey: extensionCanSuppressKey) as? Bool ?? true
    }
}
