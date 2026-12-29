import Foundation

/// Lets a script take store screenshots on a simulator: `xcrun simctl launch booted com.denibol.mintzo -ScreenshotScreen calls`
/// starts the sample-data mode and opens that screen. It exists in Debug builds only; in a release build `screen` is
/// always nil, so none of this can happen.
enum ScreenshotMode {
    enum Screen: String {
        case chats, chat, group, calls, contacts, settings

        /// The chat a screen opens, if it is one.
        var chatJid: String? {
            switch self {
            case .chat: "alice@mintzo.demo"
            case .group: "hike@conference.mintzo.demo"
            default: nil
            }
        }

        var tab: MintzoTab {
            switch self {
            case .chats, .chat, .group: .chats
            case .calls: .calls
            case .contacts: .contacts
            case .settings: .settings
            }
        }
    }

    #if DEBUG
    static let screen: Screen? = UserDefaults.standard.string(forKey: "ScreenshotScreen").flatMap(Screen.init(rawValue:))
    #else
    static let screen: Screen? = nil
    #endif

    static var isActive: Bool { screen != nil }

    /// Opens the requested screen of the sample data.
    @MainActor
    static func show(in model: AppModel, selection: MintzoTabSelection) {
        guard let screen, model.isDemo else { return }
        selection.tab = screen.tab
        if let jid = screen.chatJid { model.pendingChatJid = jid }
    }
}
