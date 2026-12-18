import MintzaCore
import SwiftUI
import UIKit

struct MessageBubbleView: View {
    let item: TimelineMessage
    let isGroup: Bool
    var allowsReactions = true
    let onReact: (String) -> Void

    private var row: MessageRow { item.row }
    private var message: Message { row.message }
    private var isOutgoing: Bool { message.direction == .outgoing }
    private var showsAvatar: Bool { item.position == .last || item.position == .single }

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
    }

    @ViewBuilder
    private var avatarSlot: some View {
        if showsAvatar {
            AvatarView(name: message.senderNick ?? message.senderJid, seed: message.senderJid, size: 28)
        } else {
            Color.clear.frame(width: 28, height: 28)
        }
    }

    private var bubble: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(row.attachments) { attachment in
                AttachmentPreviewView(attachment: attachment)
            }
            if message.isRetracted {
                Text("This message was deleted").italic()
            } else if message.decryptionFailed {
                Text("Encrypted message that couldn't be decrypted").italic()
            } else if !message.body.isEmpty {
                Text(verbatim: message.body)
                    .multilineTextAlignment(.leading)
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
                    ForEach(Theme.quickReactions, id: \.self) { emoji in
                        Button {
                            onReact(emoji)
                        } label: {
                            Text(emoji)
                        }
                    }
                }
                .controlGroupStyle(.palette)
            }
            if !message.body.isEmpty {
                Button {
                    UIPasteboard.general.string = message.body
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 3) {
            if message.editedAt != nil { Text("edited") }
            if message.isEncrypted { Image(systemName: "lock.fill") }
            Text(message.sentAt, format: .dateTime.hour().minute())
            if isOutgoing { StatusIcon(status: message.status) }
        }
        .font(.caption2)
        .foregroundStyle(isOutgoing ? Color.white.opacity(0.75) : Color.secondary)
    }
}
