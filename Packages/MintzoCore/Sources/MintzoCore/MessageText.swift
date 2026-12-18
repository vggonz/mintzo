import Foundation

/// Plain-text conventions of message bodies.
public enum MessageText {
    /// The text of an action message (XEP-0245: a body starting with "/me "), or `nil` for any other message.
    public static func action(in body: String) -> String? {
        guard body.hasPrefix("/me ") else { return nil }
        let text = body.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// A web address found in a message: where it is and where it leads.
    public struct Link: Sendable, Equatable {
        public let range: Range<String.Index>
        public let url: URL
    }

    private static let leadingPunctuation: Set<Character> = ["(", "[", "{", "<", "\"", "'", "“", "«"]
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", ">", "\"", "'", "”", "»"]

    /// The web addresses in a text: words starting with `http://`, `https://` or `www.`. The punctuation that wraps
    /// an address in prose (a full stop, a closing parenthesis that does not match an opening one) is left out.
    /// Only web schemes are linked, so a message cannot make a tap open anything else.
    public static func links(in text: String) -> [Link] {
        var found: [Link] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            if start < index, let link = link(in: text, word: start..<index) { found.append(link) }
        }
        return found
    }

    /// Anything longer is not a link someone typed, and bounds the work done on a hostile message.
    private static let maxLinkLength = 2048

    private static func link(in text: String, word: Range<String.Index>) -> Link? {
        var start = word.lowerBound
        var end = word.upperBound
        while start < end, leadingPunctuation.contains(text[start]) { start = text.index(after: start) }
        guard text.index(start, offsetBy: maxLinkLength + 1, limitedBy: end) == nil else { return nil }
        var opening = 0
        var closing = 0
        for character in text[start..<end] {
            if character == "(" { opening += 1 } else if character == ")" { closing += 1 }
        }
        while start < end {
            let last = text[text.index(before: end)]
            guard trailingPunctuation.contains(last) else { break }
            // A closing parenthesis belongs to the address when it closes one opened inside it.
            if last == ")" {
                if opening >= closing { break }
                closing -= 1
            }
            end = text.index(before: end)
        }
        let candidate = String(text[start..<end])
        let lowered = candidate.lowercased()
        let address: String
        if lowered.hasPrefix("https://") || lowered.hasPrefix("http://") {
            address = candidate
        } else if lowered.hasPrefix("www.") {
            address = "https://" + candidate
        } else {
            return nil
        }
        guard let url = URL(string: address), let host = url.host, host.contains(".") || host == "localhost" else { return nil }
        return Link(range: start..<end, url: url)
    }
}
