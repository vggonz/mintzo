import MintzoCore
import SwiftUI

/// The text of a message. Lines that quote another message (they start with ">") are set apart from what the sender
/// wrote, a fenced block ("```" lines) is shown as code, spans such as *strong* are styled, and web addresses in the
/// rest open in the browser.
struct MessageBody: View {
    let text: String
    let isOutgoing: Bool
    /// Names the author of a quote, for chats where an address is shown as the name of the person.
    var authorName: (String) -> String = { $0 }
    /// Called with the quoted text when a quote is tapped, to go to the message it comes from.
    var onTapQuote: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(MessageText.blocks(in: text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let value):
                    LinkedText(text: value, tint: isOutgoing ? .white : .accentColor)
                case .preformatted(let code):
                    Text(verbatim: code)
                        .font(.system(.callout, design: .monospaced))
                        .multilineTextAlignment(.leading)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isOutgoing ? Color.white.opacity(0.18) : Color.black.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 8))
                case .quote(let author, let value):
                    QuoteFrame(isOutgoing: isOutgoing) {
                        VStack(alignment: .leading, spacing: 1) {
                            if let author {
                                Text(verbatim: authorName(author)).font(.caption.weight(.semibold))
                            }
                            if !value.isEmpty {
                                LinkedText(text: value, tint: isOutgoing ? .white : .accentColor, styled: false)
                                    .font(.caption).lineLimit(8)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let onTapQuote, !value.isEmpty { onTapQuote(value) }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(onTapQuote != nil && !value.isEmpty ? .isButton : [])
                }
            }
        }
    }
}
