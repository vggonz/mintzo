import MintzoCore
import SwiftUI

/// An `xmpp:` link the app was asked to open, kept until the chat list picks it up. `link` is nil when the text
/// could not be read as a link.
struct IncomingLink: Identifiable, Equatable {
    let id = UUID()
    let link: XMPPLink?
}

/// Asks for the check of the fingerprints that came with a link.
struct FingerprintRequest: Identifiable {
    let id = UUID()
    let jid: String
    let keys: [OMEMOFingerprint.ScannedKey]
}

/// Asks before a contact from a link is added.
struct AddContactRequest: Identifiable {
    let id = UUID()
    let jid: String
    let name: String?
}

/// The encryption details of a contact opened from a link, with the link's fingerprints compared against them.
struct FingerprintCheckSheet: View {
    let model: AppModel
    let request: FingerprintRequest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            EncryptionDetailsView(model: model, jid: request.jid, linkedKeys: request.keys)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

/// Decides what an `xmpp:` link does. A link comes from anywhere (another app, a web page, a message), so apart from
/// opening a chat, which sends nothing, every action waits for the user's confirmation.
@MainActor
enum LinkRouter {
    enum Notice {
        case unsupported
        case signInNeeded

        var text: LocalizedStringKey {
            switch self {
            case .unsupported: "This link isn't supported by Mintzo."
            case .signInNeeded: "Sign in to open this link."
            }
        }
    }

    enum Outcome: Equatable {
        case openChat(jid: String, kind: ConversationKind)
        case join(address: String, password: String)
        case confirmAdd(jid: String, name: String?)
        case confirmFingerprints(jid: String, keys: [OMEMOFingerprint.ScannedKey])
        case notice(Notice)
    }

    /// What the diagnostics log says about an outcome: its kind, never the address.
    static func logName(of outcome: Outcome) -> String {
        switch outcome {
        case .openChat: "open chat"
        case .join: "join sheet"
        case .confirmAdd: "add contact question"
        case .confirmFingerprints: "fingerprints question"
        case .notice(let notice): notice == .unsupported ? "notice: unsupported" : "notice: sign in"
        }
    }

    static func outcome(for incoming: IncomingLink, model: AppModel) -> Outcome {
        guard let link = incoming.link else { return .notice(.unsupported) }
        guard !model.isDemo else { return .notice(.signInNeeded) }
        // Without a user part the address names a server, which none of the actions can use.
        guard link.hasLocalPart else { return .notice(.unsupported) }
        let existing = model.conversations.first { $0.conversation.jid == link.jid }?.conversation
        switch link.action {
        case .message:
            return .openChat(jid: link.jid, kind: existing?.kind ?? .chat)
        case .join(let password):
            if let existing, existing.kind == .groupchat { return .openChat(jid: link.jid, kind: .groupchat) }
            return .join(address: link.jid, password: password ?? "")
        case .roster(let name):
            let isKnown = model.isSelf(link.jid) || model.contacts.contains { $0.jid == link.jid }
            if isKnown { return .openChat(jid: link.jid, kind: .chat) }
            return .confirmAdd(jid: link.jid, name: name)
        case .omemo(let keys):
            return .confirmFingerprints(jid: link.jid, keys: keys)
        case .unsupported:
            return .notice(.unsupported)
        }
    }
}
