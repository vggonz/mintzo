import Foundation

/// User defaults shared between Settings (`@AppStorage`) and the model.
enum Preferences {
    static let readMarkersKey = "sendReadMarkers"
    static let typingStateKey = "sendTypingState"
    static let omemoByDefaultKey = "omemoByDefault"

    static var sendsReadMarkers: Bool { bool(readMarkersKey) }
    static var sendsTypingState: Bool { bool(typingStateKey) }
    static var usesOMEMOByDefault: Bool { bool(omemoByDefaultKey) }

    /// All options default to on, like the clients Mintza talks to.
    private static func bool(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
