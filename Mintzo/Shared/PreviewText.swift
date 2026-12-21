import Foundation
import MintzoCore

/// The words in a chat list row or a notification that stand for what a message holds. Compiled into the app and its
/// notification extension; each takes the strings from its own catalog.
enum PreviewText {
    static func attachmentSummary(_ kind: AttachmentKind?) -> String {
        switch kind {
        case .image: String(localized: "📷 Photo")
        case .video: String(localized: "🎥 Video")
        case .audio: String(localized: "🎤 Audio")
        case .file: String(localized: "📎 File")
        case nil: ""
        }
    }

    /// A message body as it reads in the chat list and in notifications: a shared position says "Location", and the
    /// quote a reply carries and the marks that style the text are left out.
    static func previewText(forBody body: String) -> String {
        GeoURI.parse(body: body) == nil ? MessageText.summary(body) : String(localized: "📍 Location")
    }

    /// What a notification shows for `body`; in a room, who wrote it comes first.
    static func notificationText(for body: NotificationBody, senderNick: String?) -> String {
        let text: String
        switch body {
        case .hidden: return String(localized: "New message")
        case .incomingCall(let media):
            return media == .video ? String(localized: "Incoming video call") : String(localized: "Incoming call")
        case .unreadable: text = String(localized: "Encrypted message")
        case .location: text = String(localized: "📍 Location")
        case .attachment(let kind): text = attachmentSummary(kind)
        case .text(let value): text = value
        }
        return senderNick.map { "\($0): \(text)" } ?? text
    }
}

/// Names the app and its extensions agree on.
enum NotificationKeys {
    /// The category of message alerts; the app registers it with the summary wording.
    static let category = "mintzo.message"
    /// The conversation an alert belongs to, in the user info (also what opens the chat when it is tapped).
    static let jid = "jid"
}
