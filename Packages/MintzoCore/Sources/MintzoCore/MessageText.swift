import Foundation

/// Plain-text conventions of message bodies.
public enum MessageText {
    /// The text of an action message (XEP-0245: a body starting with "/me "), or `nil` for any other message.
    public static func action(in body: String) -> String? {
        guard body.hasPrefix("/me ") else { return nil }
        let text = body.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// A part of a message body: ordinary text, or a quote of another message.
    public enum Block: Sendable, Equatable {
        case text(String)
        /// `author` is the name from a leading "Anna wrote:" line, when the quote has one.
        case quote(author: String?, text: String)
    }

    /// Bodies longer than this are not split: the work stays bounded for a hostile message.
    private static let maxSplitLength = 100_000

    /// Splits a body into text and quotes. A quote is made of consecutive lines that start with `>` and an optional
    /// space (XEP-0393). Only the first level is a quote: it is the message being answered. Deeper levels (`>>`,
    /// `> >`) are what that message itself quoted, so they are left out. A body whose only quote lines are deeper
    /// ones keeps them as a quote rather than showing nothing.
    public static func blocks(in body: String) -> [Block] {
        guard body.utf8.count <= maxSplitLength, body.contains(">") else { return [.text(body)] }
        let lines = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(quoteLine)
        guard lines.contains(where: { $0.depth > 0 }) else { return [.text(body)] }
        var blocks = assemble(lines, keepingDeeperLevels: false)
        if blocks.isEmpty { blocks = assemble(lines, keepingDeeperLevels: true) }
        return blocks.isEmpty ? [.text(body)] : blocks
    }

    /// The body without its quotes, for places that show one line: the chat list and notifications. A message that
    /// is only a quote keeps the quoted text.
    public static func withoutQuotes(_ body: String) -> String {
        let blocks = blocks(in: body)
        let texts = blocks.compactMap { block -> String? in
            if case .text(let text) = block { return text }
            return nil
        }
        if !texts.isEmpty { return texts.joined(separator: "\n") }
        return blocks.compactMap { block -> String? in
            if case .quote(_, let text) = block { return text }
            return nil
        }.joined(separator: "\n")
    }

    private struct QuoteLine {
        var depth: Int
        var content: Substring
    }

    private static func quoteLine(_ line: Substring) -> QuoteLine {
        var rest = line
        var depth = 0
        while rest.first == ">" {
            depth += 1
            rest = rest.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
        }
        return QuoteLine(depth: depth, content: rest)
    }

    private static func assemble(_ lines: [QuoteLine], keepingDeeperLevels: Bool) -> [Block] {
        var blocks: [Block] = []
        var text: [Substring] = []
        var quote: [Substring] = []

        func flushText() {
            let trimmed = trimmingBlankLines(text)
            text = []
            if !trimmed.isEmpty { blocks.append(.text(trimmed.joined(separator: "\n"))) }
        }
        func flushQuote() {
            var trimmed = trimmingBlankLines(quote).map(String.init)
            quote = []
            guard !trimmed.isEmpty else { return }
            let author = ReplyFallback.takeAuthor(from: &trimmed)
            blocks.append(.quote(author: author, text: trimmed.joined(separator: "\n")))
        }

        for line in lines {
            if line.depth == 0 {
                flushQuote()
                text.append(line.content)
            } else if line.depth == 1 || keepingDeeperLevels {
                flushText()
                quote.append(line.content)
            }
        }
        flushText()
        flushQuote()
        return blocks
    }

    private static func trimmingBlankLines(_ lines: [Substring]) -> [Substring] {
        func isBlank(_ line: Substring) -> Bool { line.allSatisfy(\.isWhitespace) }
        guard let first = lines.firstIndex(where: { !isBlank($0) }), let last = lines.lastIndex(where: { !isBlank($0) }) else {
            return []
        }
        return Array(lines[first...last])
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
