import Foundation

/// Plain-text conventions of message bodies.
public enum MessageText {
    /// The text of an action message (XEP-0245: a body starting with "/me "), or `nil` for any other message.
    public static func action(in body: String) -> String? {
        guard body.hasPrefix("/me ") else { return nil }
        let text = body.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
