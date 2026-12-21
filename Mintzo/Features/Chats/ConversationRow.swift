import MintzoCore
import SwiftUI

struct ConversationRow: View {
    let item: ConversationListItem
    var isTyping = false
    var supportsEncryption = true

    private var conversation: Conversation { item.conversation }
    private var hasUnread: Bool { conversation.unreadCount > 0 }

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(name: conversation.displayTitle, seed: conversation.jid, size: 48)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(verbatim: conversation.displayTitle)
                        .font(.headline)
                        .lineLimit(1)
                    if conversation.omemoEnabled && supportsEncryption {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if item.roomKind == .channel {
                        Image(systemName: "number")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Channel"))
                    }
                    Spacer(minLength: 4)
                    Text(verbatim: TimeLabel.listLabel(for: conversation.lastActivityAt))
                        .font(.caption)
                        .foregroundStyle(hasUnread && !conversation.isMuted() ? Color.accentColor : Color.secondary)
                }

                HStack(spacing: 6) {
                    preview
                    Spacer(minLength: 4)
                    trailing
                }
            }
        }
    }

    private var previewText: String {
        let body = item.lastBody.map { PreviewText.previewText(forBody: $0) } ?? ""
        let parts = [item.lastAttachmentKind.map { PreviewText.attachmentSummary($0) }, body.isEmpty ? nil : body]
        let text = parts.compactMap { $0 }.joined(separator: " ")
        return item.lastDirection == .outgoing ? String(localized: "You: \(text)") : text
    }

    @ViewBuilder
    private var preview: some View {
        if isTyping {
            Text("typing…")
                .italic()
                .font(.subheadline)
                .foregroundStyle(Color.accentColor)
        } else if let draft = conversation.draft {
            HStack(spacing: 4) {
                Text("Draft:").foregroundStyle(.red)
                Text(verbatim: draft.replacingOccurrences(of: "\n", with: " "))
                    .lineLimit(2)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 4) {
                if item.lastDirection == .outgoing, let status = item.lastStatus {
                    StatusIcon(status: status)
                        .foregroundStyle(status == .displayed ? Color.accentColor : Color.secondary)
                }
                if item.lastIsRetracted {
                    Text("This message was deleted").italic()
                        .lineLimit(2)
                } else if item.lastDecryptionFailed {
                    Text("Encrypted message").italic()
                        .lineLimit(2)
                } else if item.lastAttachmentKind != nil || item.lastBody?.isEmpty == false {
                    Text(verbatim: previewText)
                        .lineLimit(2)
                } else {
                    Text("No messages yet").italic()
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        HStack(spacing: 6) {
            if conversation.isMuted() {
                Image(systemName: "bell.slash.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if hasUnread {
                UnreadBadge(count: conversation.unreadCount, isMuted: conversation.isMuted())
            } else if conversation.isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
