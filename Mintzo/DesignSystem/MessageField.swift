import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The text field of the composer. SwiftUI's `TextField` offers Paste only for text, so this wraps a `UITextView` that
/// also offers it when the clipboard holds pictures or videos, and hands those over instead of inserting them.
struct MessageField: View {
    @Binding var text: String
    /// Whether the field has the keyboard.
    @Binding var isFocused: Bool
    /// Receives what the clipboard holds when it is pictures or videos. Without it Paste stays for text only.
    var onPasteMedia: (([NSItemProvider]) -> Void)?

    var body: some View {
        MessageTextView(text: $text, isFocused: $isFocused, onPasteMedia: onPasteMedia)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Message")
                        .foregroundStyle(Color(uiColor: .placeholderText))
                        .padding(.horizontal, MessageTextView.horizontalInset)
                        .padding(.vertical, MessageTextView.verticalInset)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
    }
}

private struct MessageTextView: UIViewRepresentable {
    static let horizontalInset: CGFloat = 14
    static let verticalInset: CGFloat = 8
    static let maxLines: CGFloat = 5

    @Binding var text: String
    @Binding var isFocused: Bool
    var onPasteMedia: (([NSItemProvider]) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PasteableTextView {
        let view = PasteableTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textColor = .label
        view.font = UIFont.preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(
            top: Self.verticalInset, left: Self.horizontalInset, bottom: Self.verticalInset, right: Self.horizontalInset)
        view.textContainer.lineFragmentPadding = 0
        view.alwaysBounceVertical = false
        view.accessibilityLabel = String(localized: "Message")
        view.text = text
        return view
    }

    func updateUIView(_ view: PasteableTextView, context: Context) {
        context.coordinator.parent = self
        view.onPasteMedia = onPasteMedia
        // What the user types, composed text included, is already in the binding, so a difference means the draft was
        // changed from outside (sent, edited, cleared) and the pending composition has to give way.
        if view.text != text {
            view.unmarkText()
            view.text = text
        }
        context.coordinator.syncFocus(of: view)
    }

    /// Grows with the text from one line to `maxLines`, then scrolls.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: PasteableTextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 280
        let line = ceil((view.font ?? UIFont.preferredFont(forTextStyle: .body)).lineHeight)
        let chrome = Self.verticalInset * 2
        // A width too small to lay text out in (a size probe) counts as one line.
        guard width > 40 else { return CGSize(width: width, height: line + chrome) }
        let fitting = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let tallest = line * Self.maxLines + chrome
        let scrolls = fitting > tallest + 1
        if view.isScrollEnabled != scrolls { view.isScrollEnabled = scrolls }
        return CGSize(width: width, height: min(max(fitting, line + chrome), tallest))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MessageTextView

        init(_ parent: MessageTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            if parent.text != textView.text { parent.text = textView.text }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused { parent.isFocused = false }
        }

        /// Gives or takes the keyboard when the binding asks for it. It runs after the current update, and reads the
        /// binding again then, so that a tap that already moved the keyboard isn't undone by an older value.
        func syncFocus(of view: UITextView) {
            guard parent.isFocused != view.isFirstResponder else { return }
            DispatchQueue.main.async { [weak view, weak self] in
                guard let view, let self else { return }
                if self.parent.isFocused, !view.isFirstResponder {
                    view.becomeFirstResponder()
                } else if !self.parent.isFocused, view.isFirstResponder {
                    view.resignFirstResponder()
                }
            }
        }
    }
}

/// A text view whose Paste also takes pictures and videos off the clipboard.
final class PasteableTextView: UITextView {
    var onPasteMedia: (([NSItemProvider]) -> Void)?

    /// Whether Paste should take the clipboard as media: pictures from Photos, screenshots and web pictures qualify.
    /// Rich text that carries a picture along (a note, a page) is still pasted as text. Only the kinds of the items are
    /// read here, which doesn't raise the system's paste prompt.
    private var clipboardHoldsMedia: Bool {
        guard onPasteMedia != nil else { return false }
        let board = UIPasteboard.general
        if board.hasStrings && !board.hasURLs { return false }
        return board.types.contains { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .image) || type.conforms(to: .movie)
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.paste(_:)), clipboardHoldsMedia { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        if clipboardHoldsMedia {
            let providers = UIPasteboard.general.itemProviders.filter { provider in
                provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
            }
            if !providers.isEmpty {
                onPasteMedia?(providers)
                return
            }
        }
        super.paste(sender)
    }
}
