import MintzoCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lets the composer change the text of its field the way a person would: the result goes back through the same path
/// as typing, so the binding and the draft follow.
@MainActor
final class MessageFieldController {
    fileprivate weak var view: PasteableTextView?

    func apply(text: String, selection: NSRange) {
        view?.apply(text: text, selection: selection)
    }
}

/// The text field of the composer. SwiftUI's `TextField` offers Paste only for text, so this wraps a `UITextView` that
/// also offers it when the clipboard holds pictures or videos, and hands those over instead of inserting them.
struct MessageField: View {
    @Binding var text: String
    /// Whether the field has the keyboard.
    @Binding var isFocused: Bool
    /// Where the caret or the selection is, so the composer can tell what is being typed there.
    @Binding var selection: NSRange
    var controller: MessageFieldController
    /// Receives what the clipboard holds when it is pictures or videos. Without it Paste stays for text only.
    var onPasteMedia: (([NSItemProvider]) -> Void)?

    var body: some View {
        MessageTextView(
            text: $text, isFocused: $isFocused, selection: $selection, controller: controller,
            onPasteMedia: onPasteMedia
        )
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
    @Binding var selection: NSRange
    var controller: MessageFieldController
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
        controller.view = view
        return view
    }

    func updateUIView(_ view: PasteableTextView, context: Context) {
        context.coordinator.parent = self
        view.onPasteMedia = onPasteMedia
        controller.view = view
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

        func textViewDidChangeSelection(_ textView: UITextView) {
            let range = textView.selectedRange
            // Often raised while SwiftUI is updating the view, when the binding must not be written.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.selection != range else { return }
                self.parent.selection = range
            }
        }

        /// Adds the formatting commands to the menu of a selection.
        func textView(
            _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard range.length > 0 else { return UIMenu(children: suggestedActions) }
            let commands = Self.commands.map { command in
                UIAction(title: command.title, image: UIImage(systemName: command.symbol)) { [weak textView] _ in
                    guard let view = textView as? PasteableTextView,
                        let edit = ComposerFormatting.toggle(command.mark, in: view.text, selection: range)
                    else { return }
                    view.apply(text: edit.text, selection: edit.selection)
                }
            }
            let format = UIMenu(
                title: String(localized: "Format"), image: UIImage(systemName: "textformat"), children: commands)
            return UIMenu(children: suggestedActions + [format])
        }

        private static let commands: [(mark: ComposerFormatting.Mark, title: String, symbol: String)] = [
            (.strong, String(localized: "Bold"), "bold"),
            (.emphasis, String(localized: "Italic"), "italic"),
            (.strike, String(localized: "Strikethrough"), "strikethrough"),
            (.monospace, String(localized: "Monospace"), "chevron.left.forwardslash.chevron.right"),
        ]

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

    /// Replaces the whole text and the selection, and tells the delegate as an edit by the user would.
    func apply(text newText: String, selection: NSRange) {
        unmarkText()
        text = newText
        let length = (newText as NSString).length
        let location = min(max(selection.location, 0), length)
        selectedRange = NSRange(location: location, length: min(max(selection.length, 0), length - location))
        delegate?.textViewDidChange?(self)
    }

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
