import MintzoCore
import SwiftUI
import UIKit

/// What deleting a message means: our own taken back, or somebody else's taken down by a moderator.
enum MessageDeletion {
    case own, moderation
}

struct MessageBubbleView: View {
    let item: TimelineMessage
    let isGroup: Bool
    let attachments: AttachmentCoordinator
    /// Present when previews of linked pages are switched on.
    var linkPreviews: LinkPreviews?
    /// What the preview of this message is doing. It is kept by the chat, not by the row: a list that reuses its rows
    /// would lose it.
    let linkPreview: LinkPreviewModel
    /// The other side of a one-to-one chat, named in "/me" actions and in quotes.
    var peerName = ""
    var peerJid = ""
    var myJid = ""
    /// Whether encryption is switched on for the conversation, so that a message in the clear can be marked.
    var conversationIsEncrypted = false
    var allowsReactions = true
    /// The emojis offered in the long-press menu.
    var reactionEmojis = ReactionPalette.defaultEmojis
    /// Called for a failed message; the flag asks to send it without encryption.
    var onRetry: ((_ unencrypted: Bool) -> Void)?
    /// Present when the message can be edited.
    var onEdit: (() -> Void)?
    /// Present when the message can be deleted (taken back, or taken down by a moderator). The bubble asks first, so
    /// that the dialog opens next to the message; `onConfirmDelete` runs once the user agreed.
    var deletion: MessageDeletion?
    var onConfirmDelete: (() -> Void)?
    /// Present when the message can be answered.
    var onReply: (() -> Void)?
    /// Called with the id of the message a reply answers when its quote is tapped.
    var onShowReplied: ((Int64) -> Void)?
    /// Called with the text a reply quotes when that message is not known by id, to look for it by what it says.
    var onShowRepliedText: ((String) -> Void)?
    /// Called with the quoted text when a quote written into the message text (lines starting with ">") is tapped.
    var onShowQuote: ((String) -> Void)?
    let onReact: (String) -> Void

    @State private var layoutProbe = ReplyLayoutProbe()
    @State private var confirmsDelete = false

    private var row: MessageRow { item.row }
    private var message: Message { row.message }
    /// Whether the quote of the message it answers is shown above the text.
    private var hasReplyQuote: Bool { row.replyTo != nil && !message.isRetracted }
    private var isOutgoing: Bool { message.direction == .outgoing }
    private var showsAvatar: Bool { item.position == .last || item.position == .single }
    /// Whether a message arrived in the clear although the conversation is encrypted; the missing lock is easy to
    /// miss, so it is said in words. Outgoing messages are not marked: the user chose how they were sent.
    private var isUnencryptedInEncryptedChat: Bool {
        conversationIsEncrypted && !isOutgoing && !message.isEncrypted && !message.isRetracted
    }
    /// Reply bubbles report their widths to the diagnostics log, but only while detailed logging is on.
    private var probesReplyLayout: Bool { hasReplyQuote && ExtensionLog.isDetailed }
    /// Who performs a "/me" action (XEP-0245).
    private var actionAuthor: String {
        if isOutgoing { return String(localized: "You") }
        return message.senderNick ?? peerName
    }

    /// In a one-to-one chat the people in a quote are named; in a room an address or nickname is what tells people apart.
    private var quoteAuthorName: (String) -> String {
        guard !isGroup, !peerJid.isEmpty else { return { $0 } }
        let peerJid = peerJid, peerName = peerName, myJid = myJid, you = String(localized: "You")
        return {
            ReplyFallback.displayAuthor($0, peerJid: peerJid, peerName: peerName, myJid: myJid, myName: you)
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if isOutgoing {
                Spacer(minLength: 56)
            } else if isGroup {
                avatarSlot
            }
            VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 2) {
                if item.showsSenderName, let nick = message.senderNick {
                    Text(verbatim: nick)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.avatarPalette[AvatarStyle.paletteIndex(for: message.senderJid) % Theme.avatarPalette.count])
                        .padding(.leading, 12)
                }
                // A confirmation dialog opens next to the view it is attached to: the bubble, not the whole chat.
                bubble.confirmationDialog("Delete this message?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { onConfirmDelete?() }
                } message: {
                    switch deletion {
                    case .moderation: Text("As a moderator you remove it for everyone in the group.")
                    default: Text("It disappears here at once. Contacts whose app supports it will no longer see it.")
                    }
                }
                if !row.reactions.isEmpty {
                    ReactionChipsView(reactions: row.reactions, onTap: onReact)
                        .padding(.horizontal, 6)
                }
            }
            if !isOutgoing {
                Spacer(minLength: 56)
            }
        }
        .padding(.top, item.position == .first || item.position == .single ? 6 : 0)
        .replySwipe(onReply)
    }

    @ViewBuilder
    private var avatarSlot: some View {
        if showsAvatar {
            AvatarView(name: message.senderNick ?? message.senderJid, seed: message.senderJid, size: 28, showsPicture: false)
        } else {
            Color.clear.frame(width: 28, height: 28)
        }
    }

    /// The link of this message that gets a preview, when previews are switched on.
    private var previewURL: URL? {
        guard linkPreviews != nil, row.attachments.isEmpty else { return nil }
        return LinkPreviewPolicy.eligibleURL(in: message.body)
    }

    private func startLinkPreview(_ url: URL?) async {
        guard let url, let linkPreviews, let id = message.id else {
            linkPreview.reset()
            return
        }
        await linkPreview.start(url: url, messageId: id, previews: linkPreviews)
    }

    private var bubble: some View {
        // The bubble aligns its content to the trailing edge so that the time sits there. Under a reply quote, which
        // is as wide as the bubble, that would push every narrower line of text against the trailing edge too, so
        // there the content lines up on the leading edge and only the time goes to the trailing one.
        VStack(alignment: hasReplyQuote ? .leading : .trailing, spacing: 4) {
            if let context = row.replyTo, !message.isRetracted {
                ReplyQuoteView(
                    context: context, isOutgoing: isOutgoing, authorName: quoteAuthorName, onTap: onShowReplied,
                    onTapText: onShowRepliedText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .probeWidth(if: probesReplyLayout) { layoutProbe.note(.quote, $0) }
            }
            ForEach(row.attachments) { attachment in
                AttachmentPreviewView(
                    attachment: attachment, coordinator: attachments,
                    isUploading: isOutgoing && message.status == .pending && !attachment.isUploaded)
            }
            if message.isRetracted {
                Text("This message was deleted").italic()
            } else if message.decryptionFailed {
                Text("Encrypted message that couldn't be decrypted").italic()
            } else if let place = GeoURI.parse(body: message.body) {
                LocationPreviewView(place: place)
            } else if let action = MessageText.action(in: message.body) {
                LinkedText(text: "* \(actionAuthor) \(action)", tint: isOutgoing ? .white : .accentColor, styled: false)
                    .italic()
            } else if !message.body.isEmpty {
                // The text and the card under it, which is wider, line up on the leading edge of their own stack.
                // Looking for the link goes through the whole text, so it is done once for the three uses.
                let cardURL = previewURL
                VStack(alignment: .leading, spacing: 4) {
                    MessageBody(
                        text: message.body, isOutgoing: isOutgoing, authorName: quoteAuthorName, onTapQuote: onShowQuote)
                        .taskWhenVisible(id: cardURL) { await startLinkPreview(cardURL) }
                    if let cardURL, let linkPreviews {
                        LinkPreviewCard(url: cardURL, isOutgoing: isOutgoing, previews: linkPreviews, model: linkPreview)
                    }
                }
                .probeWidth(if: probesReplyLayout) { layoutProbe.note(.body, $0, chars: message.body.utf8.count) }
            }
            if hasReplyQuote {
                footer.frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                footer
            }
        }
        .probeWidth(if: probesReplyLayout) { layoutProbe.note(.bubble, $0) }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .foregroundStyle(isOutgoing ? Color.white : Color.primary)
        .background(
            isOutgoing ? Theme.outgoingBubble : Theme.incomingBubble,
            in: Theme.bubbleShape(isOutgoing: isOutgoing, position: item.position))
        .contextMenu {
            if allowsReactions {
                ControlGroup {
                    ForEach(reactionEmojis, id: \.self) { emoji in
                        Button {
                            onReact(emoji)
                        } label: {
                            Text(emoji)
                        }
                    }
                }
                .controlGroupStyle(.palette)
                // Choosing a reaction is the whole interaction: the menu must not stay open over the message.
                .menuActionDismissBehavior(.enabled)
            }
            if let onReply {
                Button(action: onReply) {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }
            }
            if !message.body.isEmpty {
                Button {
                    UIPasteboard.general.string = message.body
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }
            if isOutgoing, message.status == .failed, let onRetry {
                Button { onRetry(false) } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                }
                if message.isEncrypted {
                    Button(role: .destructive) { onRetry(true) } label: {
                        Label("Send without encryption", systemImage: "lock.open")
                    }
                }
            }
            if let onEdit {
                Button(action: onEdit) {
                    Label("Edit", systemImage: "pencil")
                }
            }
            if deletion != nil {
                Button(role: .destructive) { confirmsDelete = true } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if isOutgoing, message.status == .failed {
                Text(Self.failureText(for: message.sendError))
                    .font(.caption2.weight(.medium))
            }
            HStack(spacing: 3) {
                if message.editedAt != nil { Text("edited") }
                if message.isEncrypted {
                    Image(systemName: "lock.fill")
                } else if isUnencryptedInEncryptedChat {
                    Image(systemName: "lock.open").accessibilityHidden(true)
                    Text("Not encrypted")
                }
                Text(message.sentAt, format: .dateTime.hour().minute())
                if isOutgoing { StatusIcon(status: message.status) }
            }
        }
        .font(.caption2)
        .foregroundStyle(isOutgoing ? Color.white.opacity(0.75) : Color.secondary)
    }

    private static func failureText(for code: String?) -> LocalizedStringKey {
        guard let code else { return "Not sent. Hold to try again." }
        switch code {
        case SendErrorCode.omemoNoKeys:
            return "This contact has no encryption keys. Hold to try again or send without encryption."
        case SendErrorCode.omemoUntrusted:
            return "None of this contact's devices is trusted. Check the encryption keys."
        case SendErrorCode.omemoUnavailable:
            return "Encryption isn't available on this device."
        case SendErrorCode.omemoRoomUnsupported:
            return "This group can't be encrypted. Hold to try again or send without encryption."
        case SendErrorCode.omemoRoomNoKeys:
            return "No other member has encryption keys. Hold to try again or send without encryption."
        case SendErrorCode.omemoFailed:
            return "The message couldn't be encrypted."
        case SendErrorCode.uploadUnavailable:
            return "This server doesn't offer file sharing."
        case SendErrorCode.uploadTooLarge:
            return "The file is larger than the server allows."
        case SendErrorCode.uploadFileMissing:
            return "The file is no longer on this device."
        case SendErrorCode.uploadRejected:
            return "The server refused the file."
        case SendErrorCode.uploadFailed:
            return "The file couldn't be uploaded. Hold to try again."
        default:
            return "Not sent. Hold to try again."
        }
    }
}

extension View {
    /// Reports the width of this view when `enabled`; with it off the view is left alone.
    @ViewBuilder
    fileprivate func probeWidth(if enabled: Bool, _ report: @escaping (CGFloat) -> Void) -> some View {
        if enabled {
            onGeometryChange(for: CGFloat.self) { $0.size.width } action: { report($0) }
        } else {
            self
        }
    }
}

/// Collects the widths of the parts of a reply bubble (its quote, its text and the whole content) and writes them to
/// Settings → Diagnostics once all three are known, to show why the text under a quote starts where it does. Numbers
/// only, each distinct line once, up to a small number per run. It is only used while detailed logging is on.
private final class ReplyLayoutProbe {
    enum Part: Int { case quote, body, bubble }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var reported: Set<String> = []
    private static let limit = 20

    private var widths: [Int?] = [nil, nil, nil]
    private var characters = 0

    func note(_ part: Part, _ width: CGFloat, chars: Int = 0) {
        widths[part.rawValue] = Int(width.rounded())
        if part == .body { characters = chars }
        guard let quote = widths[Part.quote.rawValue], let body = widths[Part.body.rawValue],
            let bubble = widths[Part.bubble.rawValue]
        else { return }
        let line = "layout: reply bubble=\(bubble) quote=\(quote) body=\(body) chars=\(characters)"
        let isNew = Self.lock.withLock { Self.reported.count < Self.limit && Self.reported.insert(line).inserted }
        if isNew { ExtensionLog.detail(line) }
    }
}
