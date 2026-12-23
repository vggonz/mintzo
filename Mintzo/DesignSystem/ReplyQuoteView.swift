import MintzoCore
import SwiftUI

/// The message a reply answers, shown at the top of the reply's bubble. Tapping it goes to that message. When the
/// message is not known by id, tapping looks for it by the text the reply quotes.
struct ReplyQuoteView: View {
    let context: ReplyContext
    let isOutgoing: Bool
    /// Names the author, for chats where an address is shown as the name of the person.
    var authorName: (String) -> String = { $0 }
    var onTap: ((Int64) -> Void)?
    var onTapText: ((String) -> Void)?

    var body: some View {
        QuoteFrame(isOutgoing: isOutgoing) {
            VStack(alignment: .leading, spacing: 1) {
                if let author {
                    Text(verbatim: author).font(.caption.weight(.semibold))
                }
                preview.font(.caption).lineLimit(2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let id = context.targetMessageId {
                onTap?(id)
            } else if canSearchByText {
                onTapText?(context.text)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(
            (onTap != nil && context.targetMessageId != nil) || (onTapText != nil && canSearchByText) ? .isButton : [])
    }

    private var canSearchByText: Bool {
        context.targetMessageId == nil && !context.isRetracted && !context.text.isEmpty
    }

    private var author: String? { context.isFromMe ? String(localized: "You") : context.author.map(authorName) }

    @ViewBuilder
    private var preview: some View {
        if context.isRetracted {
            Text("This message was deleted").italic()
        } else if !context.text.isEmpty {
            LinkedText(text: context.text, tint: isOutgoing ? .white : .accentColor, styled: false)
        } else if context.hasAttachment {
            Label("Attachment", systemImage: "paperclip")
        } else {
            Text("Message not available").italic()
        }
    }
}

/// The look of a quote inside a bubble: a bar down the left side and a tinted background. Shared by the quote of a
/// reply and by quotes written into the text of a message.
struct QuoteFrame<Content: View>: View {
    let isOutgoing: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(isOutgoing ? Color.white.opacity(0.85) : Color.accentColor)
                .frame(width: 3)
            content
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(6)
        .background(
            isOutgoing ? Color.white.opacity(0.18) : Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 8)
        )
    }
}
