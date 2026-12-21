import ImageIO
import Intents
import UIKit
import os

/// Tells the system which conversations the user writes to, so that it can offer them as targets in the share sheet.
/// The donations stay on this device; nothing about them is sent anywhere.
///
/// The system only accepts a donation from a binary whose Info.plist lists `INSendMessageIntent` under
/// `NSUserActivityTypes`; without it every donation fails (IntentsErrorDomain 1901), so both the app and the share
/// extension declare it.
enum ConversationDonor {
    /// The side of the picture handed over with a donation, in pixels.
    private static let avatarPixels = 192
    private static let reportedSuccess = OSAllocatedUnfairLock(initialState: false)

    /// Records that a message went to the conversation with `jid`: a person, or a group when `isGroup` (then `jid` is
    /// the room's address). `avatarFile` is the picture, if there is one.
    static func donate(jid: String, title: String, avatarFile: URL?, isGroup: Bool = false) {
        Task.detached(priority: .utility) {
            let image = avatarFile.flatMap(avatarData(at:)).map { INImage(imageData: $0) }
            let person = INPerson(
                personHandle: INPersonHandle(value: jid, type: .unknown), nameComponents: nil, displayName: title,
                image: image, contactIdentifier: nil, customIdentifier: jid)
            let intent = INSendMessageIntent(
                recipients: [person], outgoingMessageType: .outgoingMessageText, content: nil,
                speakableGroupName: isGroup ? INSpeakableString(spokenPhrase: title) : nil,
                conversationIdentifier: jid, serviceName: nil, sender: nil, attachments: nil)
            if isGroup, let image {
                intent.setImage(image, forParameterNamed: \INSendMessageIntent.speakableGroupName)
            }
            let interaction = INInteraction(intent: intent, response: nil)
            interaction.direction = .outgoing
            interaction.groupIdentifier = jid
            do {
                try await interaction.donate()
                // One line per run is enough to know donations work; failures are all worth a line.
                if reportedSuccess.withLock({ let first = !$0; $0 = true; return first }) {
                    ExtensionLog.add("suggestions: donated")
                }
            } catch {
                let failure = error as NSError
                ExtensionLog.add("suggestions: donation failed (\(failure.domain) \(failure.code))")
            }
        }
    }

    /// The conversation with `jid` is gone: it must not be offered any more.
    static func forget(jid: String) {
        // Donations are grouped by JID; the array overload would match interaction identifiers instead.
        Task.detached(priority: .utility) { try? await INInteraction.delete(with: jid) }
    }

    /// Signing out: nothing about this account may remain in the suggestions.
    static func forgetAll() {
        Task.detached(priority: .utility) { try? await INInteraction.deleteAll() }
    }

    /// The conversation a share sheet suggestion stands for, when the extension was opened from one.
    static func conversationJid(of intent: INIntent?) -> String? {
        (intent as? INSendMessageIntent)?.conversationIdentifier
    }

    private static func avatarData(at url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: avatarPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image).pngData()
    }
}
