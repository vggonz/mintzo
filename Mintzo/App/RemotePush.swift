import MintzoCore
import Observation
import UIKit

/// Remote (push) notifications: asks iOS for the device token and keeps what Settings and the session need to know.
/// The token is not stored; iOS hands out the current one at every launch.
@MainActor
@Observable
final class RemotePush {
    static let shared = RemotePush()

    /// The APNs token as lowercase hex, once iOS has issued it.
    private(set) var token: String?
    /// Why iOS refused to issue a token. Builds signed without the push entitlement always end here.
    private(set) var failure: String?
    /// Called when the token or the failure changes.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    /// The push service of the app server, from Info.plist so that a build can point somewhere else or have none.
    static var serviceJid: String? {
        (Bundle.main.object(forInfoDictionaryKey: "MintzoPushServiceJID") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `nil` while push is switched off, unavailable in this build or waiting for a token.
    var registration: PushRegistration? {
        guard Preferences.usesPush, let service = Self.serviceJid, let token else { return nil }
        return PushRegistration(serviceJid: service, token: token)
    }

    /// Asks iOS for a token. Safe to repeat: iOS answers with the current one, and it is what keeps it up to date.
    func registerIfWanted() {
        guard Preferences.usesPush, Self.serviceJid != nil else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    func didRegister(deviceToken: Data) {
        let hex = PushToken.hex(from: deviceToken)
        guard PushToken.isValid(hex) else {
            setFailure(String(localized: "iOS issued a token the push server can't use."))
            return
        }
        if failure != nil { failure = nil }
        guard token != hex else { return }
        token = hex
        onChange?()
    }

    /// A failed request keeps the token already held (it stays valid, so what the server has registered is left alone);
    /// the failure only explains why there is none yet, and the request is repeated when the app becomes active.
    func didFail(_ error: Error) {
        setFailure(error.localizedDescription)
    }

    private func setFailure(_ text: String) {
        guard failure != text else { return }
        failure = text
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        AppLaunch.shared.installNotificationDelegate()
        BackgroundRefresh.register()
        CallPushRegistry.shared.start()
        RemotePush.shared.registerIfWanted()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        RemotePush.shared.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        RemotePush.shared.didFail(error)
    }
}
