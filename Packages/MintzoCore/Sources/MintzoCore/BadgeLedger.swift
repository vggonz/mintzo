import Foundation

/// How many push alerts were left to show as the server worded them since the user last had the app open.
///
/// The icon badge is an absolute number the system keeps: whoever sets it replaces it. The unread messages are counted
/// from the database, but a push the notification extension could not explain has no message in the database, and used
/// to leave the badge at 1 (or unchanged), so several such alerts never added up. Each of them is counted here instead
/// and the icon shows the unread messages plus this number. Opening the app resets it: the app reads the archive then,
/// and what the alerts stood for is in the chats.
///
/// It lives in a defaults suite both processes can use.
public struct BadgeLedger {
    public static let key = "mintzo.badge.genericAlerts"
    /// When the extension last left an alert as the server worded it for a push it could not read anything about.
    public static let unreadableKey = "mintzo.badge.unreadablePush"
    /// How long such an alert stands for the pushes that follow it: one that says nothing is not worth repeating, and a
    /// message that comes much later may be a new one.
    public static let unreadableWindow: TimeInterval = 30 * 60

    private static let lock = NSLock()

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public var genericAlerts: Int {
        max(0, defaults.integer(forKey: Self.key))
    }

    @discardableResult
    public func addGenericAlert() -> Int {
        Self.lock.withLock {
            let count = genericAlerts + 1
            defaults.set(count, forKey: Self.key)
            return count
        }
    }

    /// Notes that an alert was left as the server worded it for a push nothing could be found out about. It is not
    /// counted on the icon: the message may be one the app has counted already.
    public func noteUnreadablePush(now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970, forKey: Self.unreadableKey)
    }

    /// Whether such an alert is still standing, so that another push nothing is known about can stay quiet.
    public func hasStandingUnreadablePush(now: Date = Date()) -> Bool {
        guard let notedAt = defaults.object(forKey: Self.unreadableKey) as? Double else { return false }
        let age = now.timeIntervalSince1970 - notedAt
        return age >= 0 && age <= Self.unreadableWindow
    }

    public func reset() {
        defaults.removeObject(forKey: Self.key)
        defaults.removeObject(forKey: Self.unreadableKey)
    }
}
