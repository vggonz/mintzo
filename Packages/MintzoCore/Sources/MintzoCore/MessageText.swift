import Foundation

/// Plain-text conventions of message bodies.
public enum MessageText {
    /// The text of an action message (XEP-0245: a body starting with "/me "), or `nil` for any other message.
    public static func action(in body: String) -> String? {
        guard body.hasPrefix("/me ") else { return nil }
        let text = body.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// A part of a message body: ordinary text, a quote of another message, or a block of code.
    public enum Block: Sendable, Equatable {
        case text(String)
        /// `author` is the name from a leading "Anna wrote:" line, when the quote has one.
        case quote(author: String?, text: String)
        /// Lines between two lines of three backticks (XEP-0393): shown as written, in monospace, with no styling.
        case preformatted(String)
    }

    /// Bodies longer than this are not split: the work stays bounded for a hostile message.
    private static let maxSplitLength = 100_000

    /// Splits a body into text, quotes and code blocks. A quote is made of consecutive lines that start with `>` and
    /// an optional space (XEP-0393). Only the first level is a quote: it is the message being answered. Deeper levels
    /// (`>>`, `> >`) are what that message itself quoted, so they are left out. A body whose only quote lines are
    /// deeper ones keeps them as a quote rather than showing nothing. A code block starts at a line that begins with
    /// three backticks and ends at a line of only three backticks, or at the end of the body.
    public static func blocks(in body: String) -> [Block] {
        guard body.utf8.count <= maxSplitLength, body.contains(">") || body.contains("```") else { return [.text(body)] }
        let items = items(in: body)
        let hasStructure = items.contains { item in
            switch item {
            case .code: true
            case .line(let line): line.depth > 0
            }
        }
        guard hasStructure else { return [.text(body)] }
        var blocks = assemble(items, keepingDeeperLevels: false)
        let onlyCode = blocks.allSatisfy { block in
            if case .preformatted = block { return true }
            return false
        }
        if onlyCode { blocks = assemble(items, keepingDeeperLevels: true) }
        return blocks.isEmpty ? [.text(body)] : blocks
    }

    /// The body without its quotes, for places that show one line: the chat list and notifications. A message that
    /// is only a quote keeps the quoted text.
    public static func withoutQuotes(_ body: String) -> String {
        let blocks = blocks(in: body)
        let texts = blocks.compactMap { block -> String? in
            switch block {
            case .text(let text), .preformatted(let text): text
            case .quote: nil
            }
        }
        if !texts.isEmpty { return texts.joined(separator: "\n") }
        return blocks.compactMap { block -> String? in
            if case .quote(_, let text) = block { return text }
            return nil
        }.joined(separator: "\n")
    }

    /// What a body says in one plain stretch of text: no quotes and none of the directives that style it.
    public static func summary(_ body: String) -> String {
        let blocks = blocks(in: body)
        let texts = blocks.compactMap { block -> String? in
            switch block {
            case .text(let text): MessageStyling.unstyled(text)
            case .preformatted(let code): code
            case .quote: nil
            }
        }
        if !texts.isEmpty { return texts.joined(separator: "\n") }
        return blocks.compactMap { block -> String? in
            if case .quote(_, let text) = block { return MessageStyling.unstyled(text) }
            return nil
        }.joined(separator: "\n")
    }

    private struct QuoteLine {
        var depth: Int
        var content: Substring
    }

    private enum Item {
        case line(QuoteLine)
        case code(String)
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

    private static func items(in body: String) -> [Item] {
        var items: [Item] = []
        var opening: Substring?
        var code: [Substring] = []

        func closeCode() {
            guard let fence = opening else { return }
            opening = nil
            defer { code = [] }
            if !code.isEmpty {
                items.append(.code(code.joined(separator: "\n")))
            } else if fence != "```" {
                // "```like this```" on one line is not a block: show it as the text it is.
                items.append(.line(quoteLine(fence)))
            }
        }

        for line in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if opening != nil {
                if line == "```" { closeCode() } else { code.append(line) }
            } else if line.hasPrefix("```") {
                opening = line
            } else {
                items.append(.line(quoteLine(line)))
            }
        }
        closeCode()
        return items
    }

    private static func assemble(_ items: [Item], keepingDeeperLevels: Bool) -> [Block] {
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

        for item in items {
            switch item {
            case .code(let code):
                flushText()
                flushQuote()
                blocks.append(.preformatted(code))
            case .line(let line):
                if line.depth == 0 {
                    flushQuote()
                    text.append(line.content)
                } else if line.depth == 1 || keepingDeeperLevels {
                    flushText()
                    quote.append(line.content)
                }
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

    /// A web address or an `xmpp:` link found in a message: where it is and where it leads.
    public struct Link: Sendable, Equatable {
        public let range: Range<String.Index>
        public let url: URL

        /// Whether it leads to a web page, as opposed to an `xmpp:` link.
        public var isWeb: Bool {
            let scheme = url.scheme?.lowercased()
            return scheme == "http" || scheme == "https"
        }
    }

    private static let leadingPunctuation: Set<Character> = ["(", "[", "{", "<", "\"", "'", "“", "«", "*", "_", "~", "`"]
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", ">", "\"", "'", "”", "»", "*", "_", "~", "`"]

    /// The web addresses and `xmpp:` links in a text: words starting with `http://`, `https://`, `www.` or `xmpp:`.
    /// The punctuation that wraps an address in prose (a full stop, a closing parenthesis that does not match an
    /// opening one) or styles it (`*https://example.org*`) is left out.
    /// An `xmpp:` link is also found when something that is not a letter or a number touches it (`Room:xmpp:…`,
    /// `[room](xmpp:…)`), and when invisible characters (zero-width spaces, direction marks, soft hyphens) sit in it
    /// or before it: they travel with copied text and cannot be told apart by eye.
    /// No other scheme is linked, so a message cannot make a tap open anything else. A tap on an `xmpp:` link only
    /// ever opens a confirmation in the app.
    public static func links(in text: String) -> [Link] {
        var found: [Link] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            if start < index, let link = webLink(in: text, word: start..<index) ?? xmppLink(in: text, word: start..<index) {
                found.append(link)
            }
        }
        return found
    }

    /// Anything longer is not a link someone typed, and bounds the work done on a hostile message.
    private static let maxLinkLength = 2048

    private static func webLink(in text: String, word: Range<String.Index>) -> Link? {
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

    // MARK: `xmpp:` links

    /// What a character shows once the invisible parts are taken out; `nil` when nothing is left. Unicode format
    /// characters (zero-width spaces and joiners, direction marks, byte-order marks) and the soft hyphen are
    /// invisible, so a link that carries one looks right and cannot be retyped faithfully.
    private static func visible(_ character: Character) -> Character? {
        let scalars = character.unicodeScalars
        let kept = scalars.filter { $0.properties.generalCategory != .format }
        if kept.count == scalars.count { return character }
        guard !kept.isEmpty else { return nil }
        let rest = String(String.UnicodeScalarView(kept))
        return rest.count == 1 ? rest.first : character
    }

    /// The visible characters of a word with the position each has in the text, or `nil` for a word too long to be
    /// worth looking at.
    private static func visibleCharacters(in text: String, word: Range<String.Index>) -> (characters: [Character], origins: [String.Index])? {
        var characters: [Character] = []
        var origins: [String.Index] = []
        for index in text[word].indices {
            guard let character = visible(text[index]) else { continue }
            characters.append(character)
            origins.append(index)
            // Room for the longest link plus the punctuation that may surround it.
            if characters.count > maxLinkLength + 64 { return nil }
        }
        return (characters, origins)
    }

    private static let xmppScheme: [Character] = ["x", "m", "p", "p", ":"]

    private static func isScheme(_ characters: [Character], at position: Int) -> Bool {
        guard position + xmppScheme.count <= characters.count else { return false }
        for offset in 0..<xmppScheme.count where characters[position + offset].lowercased() != String(xmppScheme[offset]) {
            return false
        }
        return true
    }

    /// Where the first `xmpp:` of a word starts, and whether a letter or a number touches it.
    private static func firstScheme(in characters: [Character], from first: Int) -> (position: Int, touchesLetter: Bool)? {
        var position = first
        while position + xmppScheme.count <= characters.count {
            if isScheme(characters, at: position) {
                let previous = position > first ? characters[position - 1] : nil
                return (position, previous.map { $0.isLetter || $0.isNumber } ?? false)
            }
            position += 1
        }
        return nil
    }

    /// The position after the last character of an address that starts at `start`: closing punctuation of the prose
    /// around it is left out, and so is a parenthesis that closes one opened before the address.
    private static func addressEnd(in characters: [Character], from start: Int) -> Int {
        var opening = 0
        var closing = 0
        for character in characters[start...] {
            if character == "(" { opening += 1 } else if character == ")" { closing += 1 }
        }
        var end = characters.count
        while end > start {
            let last = characters[end - 1]
            guard trailingPunctuation.contains(last) else { break }
            if last == ")" {
                if opening >= closing { break }
                closing -= 1
            }
            end -= 1
        }
        return end
    }

    /// The `xmpp:` link in a word: at its start or after something that is not a letter or a number, with invisible
    /// characters left out of what is checked and of the address that is built, and so out of the tap. A word that is
    /// a web address is never searched.
    private static func xmppLink(in text: String, word: Range<String.Index>) -> Link? {
        guard text[word].utf8.contains(UInt8(ascii: ":")), let (characters, origins) = visibleCharacters(in: text, word: word) else {
            return nil
        }
        var first = 0
        while first < characters.count, leadingPunctuation.contains(characters[first]) { first += 1 }
        guard characters.count - first <= maxLinkLength else { return nil }
        let head = String(characters[first...].prefix(8)).lowercased()
        if head.hasPrefix("http://") || head.hasPrefix("https://") || head.hasPrefix("www.") { return nil }
        guard let scheme = firstScheme(in: characters, from: first), !scheme.touchesLetter else { return nil }
        let end = addressEnd(in: characters, from: scheme.position)
        let candidate = String(characters[scheme.position..<end])
        guard let parsed = XMPPLink.parse(candidate), parsed.hasLocalPart, let url = URL(string: candidate) else { return nil }
        return Link(range: origins[scheme.position]..<text.index(after: origins[end - 1]), url: url)
    }

    /// Why a message that mentions `xmpp:` has no `xmpp:` link, as one line for the diagnostics log, or `nil` when
    /// it has one or has nothing that looks like one. It describes the shape of the first address (its length, the
    /// characters that are not plain ASCII and where they are, and which checks it passed) and never quotes the
    /// message.
    public static func xmppLinkDiagnosis(in text: String) -> String? {
        guard text.utf8.count <= maxSplitLength, text.contains(":") else { return nil }
        if links(in: text).contains(where: { !$0.isWeb }) { return nil }
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            guard start < index, let line = xmppDiagnosis(of: text[start..<index]) else { continue }
            return line
        }
        return nil
    }

    private static func xmppDiagnosis(of word: Substring) -> String? {
        guard word.utf8.contains(UInt8(ascii: ":")) else { return nil }
        let scalars = Array(word.unicodeScalars)
        guard scalars.count <= maxLinkLength + 64 else { return nil }
        let text = String(word)
        guard let (characters, _) = visibleCharacters(in: text, word: text.startIndex..<text.endIndex),
              let scheme = firstScheme(in: characters, from: 0) else { return nil }
        let end = addressEnd(in: characters, from: scheme.position)
        let candidate = String(characters[scheme.position..<end])
        let parsed = XMPPLink.parse(candidate)
        // A link with no local part is left as plain text on purpose, so there is nothing to explain.
        if let parsed, !parsed.hasLocalPart { return nil }
        var odd: [String] = []
        for (position, scalar) in scalars.enumerated() where !scalar.isASCII {
            guard odd.count < 8 else { break }
            odd.append("U+" + String(scalar.value, radix: 16, uppercase: true).leftPadded(to: 4) + "@\(position)")
        }
        let checks = [
            "length=\(scalars.count)",
            "touchesLetter=\(scheme.touchesLetter)",
            "parsed=\(parsed != nil)",
            "url=\(URL(string: candidate) != nil)",
            "nonASCII=[\(odd.joined(separator: ","))]",
        ]
        return "xmpp: " + checks.joined(separator: " ")
    }
}

private extension String {
    func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}
