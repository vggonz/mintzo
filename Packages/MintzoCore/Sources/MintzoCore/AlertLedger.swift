import Foundation

/// When a message that a push may be about was last stored, so the notification extension can tell that a push which
/// found nothing new in the archive is about a message that was dealt with (and alerted), rather than a message it
/// failed to find. It lives in a defaults suite both processes can use. The app and the extension each keep their own
/// entry: what the app stored while it was in the background has been alerted by it, and the extension does not wait
/// for the app then; what an earlier push run stored explains a burst of pushes, but a late message may be behind it.
public struct AlertLedger {
    /// What the app stored live while it was in the background.
    public static let appKey = "mintzo.lastLiveMessage"
    /// What the notification extension's runs stored.
    public static let extensionKey = "mintzo.lastPushRunStore"
    /// How long a stored message explains a push: pushes follow their message within seconds, and a longer memory would
    /// let a message that is late in the archive be taken for one that was dealt with.
    public static let window: TimeInterval = 15

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults, key: String = AlertLedger.appKey) {
        self.defaults = defaults
        self.key = key
    }

    public func record(now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970, forKey: key)
    }

    public func hasRecent(within window: TimeInterval = AlertLedger.window, now: Date = Date()) -> Bool {
        guard let recordedAt = defaults.object(forKey: key) as? Double else { return false }
        return abs(now.timeIntervalSince1970 - recordedAt) <= window
    }
}
