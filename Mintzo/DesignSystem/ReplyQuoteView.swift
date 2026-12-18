import MintzoCore
import SwiftUI

/// The message a reply answers, shown at the top of the reply's bubble. Tapping it goes to that message.
struct ReplyQuoteView: View {
    let context: ReplyContext
    let isOutgoing: Bool
    var onTap: ((Int64) -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(isOutgoing ? Color.white.opacity(0.85) : Color.accentColor)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                if let author {
                    Text(verbatim: author).font(.caption.weight(.semibold))
                }
                preview.font(.caption).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(6)
        .background(
            isOutgoing ? Color.white.opacity(0.18) : Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if let id = context.targetMessageId { onTap?(id) }
        }
        .accessibilityElement(children: .combine)
    }

    private var author: String? { context.isFromMe ? String(localized: "You") : context.author }

    @ViewBuilder
    private var preview: some View {
        if context.isRetracted {
            Text("This message was deleted").italic()
        } else if !context.text.isEmpty {
            Text(verbatim: context.text)
        } else if context.hasAttachment {
            Label("Attachment", systemImage: "paperclip")
        } else {
            Text("Message not available").italic()
        }
    }
}
