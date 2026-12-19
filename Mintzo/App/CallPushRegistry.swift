import MintzoCalls
import MintzoCore
import PushKit

/// Receives the call pushes. The notification extension finds a call proposal for a closed app and hands it to the
/// system, which starts the app and delivers it here. There is no push server involved: PushKit is only the way the
/// system gets the call to the app.
///
/// The system's rule is that every one of these must be reported to CallKit at once, or it stops starting the app
/// for them. `CallKitHost` does that, even before an account exists.
final class CallPushRegistry: NSObject, PKPushRegistryDelegate {
    @MainActor static let shared = CallPushRegistry()

    @MainActor private var registry: PKPushRegistry?

    /// Has to run as the app launches, so that the app is ready when the system delivers a push to it.
    @MainActor func start() {
        guard registry == nil else { return }
        CallKitHost.shared.ledger = SharedSettings.callLedger
        CallKitHost.shared.prepare()
        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        self.registry = registry
    }

    // No VoIP token is ever used: nothing sends calls to this device through a server.
    func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {}

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {}

    func pushRegistry(
        _ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType,
        completion: @escaping () -> Void
    ) {
        let call = PushCall(payload: payload.dictionaryPayload)
        MainActor.assumeIsolated {
            let rings = CallKitHost.shared.reportPushedCall(call) { completion() }
            if rings { AppLaunch.shared.wakeForCall() }
        }
    }
}
