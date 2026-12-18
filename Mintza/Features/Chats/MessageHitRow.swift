import MintzaCore
import SwiftUI

/// A message found by the search: the conversation it belongs to and the text that matched.
struct MessageHitRow: View {
    let message: Message
    let conversation: Conversation

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(name: conversation.displayTitle, seed: conversation.jid, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(verbatim: conversation.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(verbatim: TimeLabel.listLabel(for: message.sentAt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: snippet)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    /// In a group the speaker is named, as in the conversation list.
    private var snippet: String {
        if message.direction == .outgoing { return String(localized: "You: \(message.body)") }
        if conversation.kind == .groupchat, let nick = message.senderNick { return "\(nick): \(message.body)" }
        return message.body
    }
}
