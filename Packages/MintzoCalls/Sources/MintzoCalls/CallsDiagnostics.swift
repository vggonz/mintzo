import Foundation
import WebRTC

/// Smoke-test surface proving that WebRTC links into the app.
/// Replaced by the Jingle ↔ WebRTC bridge in the calls phase.
public enum CallsDiagnostics {
    public static func canCreatePeerConnectionFactory() -> Bool {
        _ = RTCPeerConnectionFactory()
        return true
    }
}
