import Foundation

/// Tells the other process that the shared database changed. The notification extension posts it after it has stored
/// messages; the app, if it is running, refreshes what it shows. Darwin notifications carry no data, and nothing is
/// delivered to a process that is suspended (it catches up when it comes back).
enum DatabaseChangeSignal {
    private static let name = "group.com.denibol.mintzo.database-changed"

    static func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
    }

    final class Observer {
        private let handler: @Sendable () -> Void

        init(handler: @escaping @Sendable () -> Void) {
            self.handler = handler
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                { _, observer, _, _, _ in
                    guard let observer else { return }
                    Unmanaged<Observer>.fromOpaque(observer).takeUnretainedValue().handler()
                },
                DatabaseChangeSignal.name as CFString, nil, .deliverImmediately)
        }

        deinit {
            CFNotificationCenterRemoveEveryObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
        }
    }
}
