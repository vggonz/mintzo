import Foundation

/// How many push alerts were left to show as the server worded them since the user last had the app open. Only a build
/// that may not drop an alert leaves any: where it may, a push nothing is known about is dropped.
///
/// The icon badge is an absolute number the system keeps: whoever sets it replaces it. The alerting messages are counted
/// from the database, but a push the notification extension could not explain has no message in the database, and used
/// to leave the badge at 1 (or unchanged), so several such alerts never added up. Each of them is counted here instead
/// and the icon shows the alerting messages plus this number. Opening the app resets it: the app reads the archive then,
/// and what the alerts stood for is in the chats.
///
/// It lives in a defaults suite both processes can use.
public struct BadgeLedger {
    public static let key = "mintzo.badge.genericAlerts"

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

    public func reset() {
        defaults.removeObject(forKey: Self.key)
    }
}
