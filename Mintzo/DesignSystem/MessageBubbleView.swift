import MintzoCore
import SwiftUI
import UIKit

struct MessageBubbleView: View {
    let item: TimelineMessage
    let isGroup: Bool
    let attachments: AttachmentCoordinator
    /// Present when previews of linked pages are switched on.
    var linkPreviews: LinkPreviews?
    /// The other side of a one-to-one chat, named in "/me" actions and in quotes.
    var peerName = ""
    var peerJid = ""
    var myJid = ""
    var allowsReactions = true
    /// The emojis offered in the long-press menu.
    var reactionEmojis = ReactionPalette.defaultEmojis
    /// Called for a failed message; the flag asks to send it without encryption.
    var onRetry: ((_ unencrypted: Bool) -> Void)?
    /// Present when the message can be edited or deleted (taken back, or taken down by a moderator).
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?
    /// Present when the message can be answered.
    var onReply: (() -> Void)?
    /// Called with the id of the message a reply answers when its quote is tapped.
    var onShowReplied: ((Int64) -> Void)?
    /// Called with the text a reply quotes when that message is not known by id, to look for it by what it says.
    var onShowRepliedText: ((String) -> Void)?
    /// Called with the quoted text when a quote written into the message text (lines starting with ">") is tapped.
    var onShowQuote: ((String) -> Void)?
    let onReact: (String) -> Void

    @State private var linkPreview = LinkPreviewModel()

    private var row: MessageRow { item.row }
    private var message: Message { row.message }
    private var isOutgoing: Bool { message.direction == .outgoing }
    private var showsAvatar: Bool { item.position == .last || item.position == .single }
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
                bubble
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
        VStack(alignment: .trailing, spacing: 4) {
            if let context = row.replyTo, !message.isRetracted {
                ReplyQuoteView(
                    context: context, isOutgoing: isOutgoing, authorName: quoteAuthorName, onTap: onShowReplied,
                    onTapText: onShowRepliedText)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                // The bubble aligns its content to the trailing edge so that the time sits there; the text and the
                // card under it, which is wider, line up on the leading edge instead.
                // Looking for the link goes through the whole text, so it is done once for the three uses.
                let cardURL = previewURL
                VStack(alignment: .leading, spacing: 4) {
                    MessageBody(
                        text: message.body, isOutgoing: isOutgoing, authorName: quoteAuthorName, onTapQuote: onShowQuote)
                        .task(id: cardURL) { await startLinkPreview(cardURL) }
                    if let cardURL, let linkPreviews {
                        LinkPreviewCard(url: cardURL, isOutgoing: isOutgoing, previews: linkPreviews, model: linkPreview)
                    }
                }
            }
            footer
        }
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
            if let onDelete {
                Button(role: .destructive, action: onDelete) {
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
                if message.isEncrypted { Image(systemName: "lock.fill") }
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
