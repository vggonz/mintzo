import Foundation
import MintzoXMPP

extension XMPPAccountSession.AppInfo {
    /// What the app's extensions report about themselves to a server. The app itself reports the device's full
    /// system version instead.
    static var forExtension: XMPPAccountSession.AppInfo {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return XMPPAccountSession.AppInfo(
            name: "Mintzo",
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            os: "iOS \(version.majorVersion).\(version.minorVersion)")
    }
}
