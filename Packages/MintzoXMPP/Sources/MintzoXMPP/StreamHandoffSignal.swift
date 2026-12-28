import Foundation

/// How the app asks the notification extension to let go of the session it holds. Darwin notifications carry no data
/// and reach every process that listens, whichever thread is running; one that nobody listens to is dropped.
public enum StreamHandoffSignal {
    private static let name = "group.com.denibol.mintzo.stream-wanted"

    public static func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
    }

    public final class Observer: @unchecked Sendable {
        private let handler: @Sendable () -> Void

        public init(handler: @escaping @Sendable () -> Void) {
            self.handler = handler
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                { _, observer, _, _, _ in
                    guard let observer else { return }
                    Unmanaged<Observer>.fromOpaque(observer).takeUnretainedValue().handler()
                },
                StreamHandoffSignal.name as CFString, nil, .deliverImmediately)
        }

        deinit {
            CFNotificationCenterRemoveEveryObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
        }
    }
}
