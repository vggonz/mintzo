import Foundation
import Martin
import MartinOMEMO

/// Smoke-test surface proving that Martin and MartinOMEMO link into the app.
/// Replaced by the real `AccountSession` actor in the connection phase.
public enum XMPPDiagnostics {
    public static let omemoNamespace = OMEMOModule.XMLNS

    public static func canCreateClient() -> Bool {
        _ = XMPPClient()
        return true
    }
}
