import MintzoCore
import SwiftUI

/// The text of a message. Lines that quote another message (they start with ">") are set apart from what the sender
/// wrote, a fenced block ("```" lines) is shown as code, spans such as *strong* are styled, and links (in the code too)
/// open when tapped.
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
                    plainText(value)
                case .preformatted(let code):
                    // Only the links are applied: the code is shown as written, but an address in it can be opened.
                    LinkedText(text: code, tint: isOutgoing ? .white : .accentColor, styled: false)
                        .font(.system(.callout, design: .monospaced))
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

    /// A long text is laid out as stretches one below the other, in the same bubble and with no seam, so that no single
    /// `Text` is as tall as the whole message: a view that big is built slowly and may not be drawn until the list
    /// scrolls. The stretches are built as they come near the window, so a message that fills many screens costs what
    /// is on screen. Short texts are one view, as before.
    @ViewBuilder
    private func plainText(_ value: String) -> some View {
        let tint: Color = isOutgoing ? .white : .accentColor
        let segments = MessageText.displaySegments(of: value)
        if segments.count > 1 {
            // A lazy stack takes its width from the stretches built so far, which would change as it scrolls.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    LinkedText(text: segment.text, tint: tint)
                        .onAppear { LongMessageProbe.note(index: index, of: segments.count, appeared: true) }
                        .onDisappear { LongMessageProbe.note(index: index, of: segments.count, appeared: false) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            LinkedText(text: value, tint: tint)
        }
    }
}
