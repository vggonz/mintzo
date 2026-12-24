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

    /// A stretch of a long text. What was cut away between it and the next one (`separator`: a line break, or nothing
    /// when the cut fell after a space or inside a word) is kept, so the pieces put back give the text exactly.
    public struct Segment: Sendable, Equatable {
        public let text: String
        public let separator: String

        public init(text: String, separator: String = "") {
            self.text = text
            self.separator = separator
        }
    }

    /// A text longer than this, or with this many lines or more, is cut into stretches to be shown.
    public static let longTextLength = 2_000
    public static let longTextLines = 40
    /// The size of the stretches a long text is shown in: a few hundred points each, so that a message that fills
    /// many screens is made of pieces far shorter than the window.
    public static let displayLength = 600
    public static let displayLines = 12

    /// The stretches a message is shown in. A text that isn't long is returned whole, so it stays one view; a long
    /// one is cut small enough for the chat to build only the stretches that are on screen.
    public static func displaySegments(of text: String) -> [Segment] {
        guard isLong(text) else { return [Segment(text: text)] }
        return segments(of: text, maxLength: displayLength, maxLines: displayLines)
    }

    /// Whether `text` is long enough to be cut into stretches.
    public static func isLong(_ text: String) -> Bool {
        exceeds(text, maxLength: longTextLength, maxLines: longTextLines)
    }

    private static func exceeds(_ text: String, maxLength: Int, maxLines: Int) -> Bool {
        text.utf8.count > maxLength || text.utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 } >= maxLines
    }

    /// Cuts a long text into consecutive stretches of at most `maxLength` characters and `maxLines` lines, to be laid
    /// one below the other as if they were still one text. One `Text` as tall as thousands of points is slow to build
    /// and is drawn late; stretches of less than a screen are not. A cut falls, in this order, at a line break (the
    /// break is the separator, and the line before it is not blank, so no stretch ends in an empty line), after a
    /// space, or between two characters when a single word is longer than the limit. A short text is returned whole.
    public static func segments(
        of text: String, maxLength: Int = longTextLength, maxLines: Int = longTextLines
    ) -> [Segment] {
        let maxLength = max(maxLength, 1)
        let maxLines = max(maxLines, 2)
        guard exceeds(text, maxLength: maxLength, maxLines: maxLines) else { return [Segment(text: text)] }

        var segments: [Segment] = []
        var start = text.startIndex
        while start < text.endIndex {
            var index = start
            var count = 0
            var lines = 1
            var previous: Character?
            var hasContent = false
            var lineBreak: String.Index?
            var afterSpace: String.Index?
            var cut: String.Index?
            while index < text.endIndex {
                if count == maxLength { cut = index; break }
                let character = text[index]
                if character == "\n" {
                    if lines == maxLines { cut = index; break }
                    lines += 1
                    if let previous, !previous.isWhitespace { lineBreak = index }
                } else if (character == " " || character == "\t") && hasContent {
                    afterSpace = text.index(after: index)
                }
                if !character.isWhitespace { hasContent = true }
                previous = character
                index = text.index(after: index)
                count += 1
            }
            guard let cut else {
                segments.append(Segment(text: String(text[start...])))
                break
            }
            if text[cut] == "\n", let previous, !previous.isWhitespace { lineBreak = cut }
            if let lineBreak {
                segments.append(Segment(text: String(text[start..<lineBreak]), separator: "\n"))
                start = text.index(after: lineBreak)
            } else if let afterSpace {
                segments.append(Segment(text: String(text[start..<afterSpace])))
                start = afterSpace
            } else {
                let separator = text[cut] == "\n" ? "\n" : ""
                segments.append(Segment(text: String(text[start..<cut]), separator: separator))
                start = separator.isEmpty ? cut : text.index(after: cut)
            }
        }
        return segments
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

    /// A web address, an `xmpp:` link or a `mailto:` link found in a message: where it is and where it leads.
    public struct Link: Sendable, Equatable {
        public let range: Range<String.Index>
        public let url: URL

        /// Whether it leads to a web page, as opposed to an `xmpp:` or `mailto:` link.
        public var isWeb: Bool {
            let scheme = url.scheme?.lowercased()
            return scheme == "http" || scheme == "https"
        }
    }

    private static let leadingPunctuation: Set<Character> = ["(", "[", "{", "<", "\"", "'", "“", "«", "*", "_", "~", "`"]
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", ">", "\"", "'", "”", "»", "*", "_", "~", "`"]

    /// The links in a text: words starting with `http://`, `https://` or `www.`, and `xmpp:` and `mailto:` links.
    /// The punctuation that wraps an address in prose (a full stop, a closing parenthesis that does not match an
    /// opening one) or styles it (`*https://example.org*`) is left out.
    /// An `xmpp:` or `mailto:` link is also found when something that is not a letter or a number touches it
    /// (`Room:xmpp:…`, `[room](xmpp:…)`), and when invisible characters (zero-width spaces, direction marks, soft
    /// hyphens) sit in it or before it: they travel with copied text and cannot be told apart by eye.
    /// Only those schemes are linked (see `LinkScheme`), so a message cannot make a tap open anything else. A tap on
    /// an `xmpp:` link only ever opens a confirmation in the app; one on a `mailto:` link opens the system mail
    /// composer with the address alone.
    public static func links(in text: String) -> [Link] {
        var found: [Link] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            if start < index, let link = webLink(in: text, word: start..<index) ?? schemeLink(in: text, word: start..<index) {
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

    // MARK: `xmpp:` and `mailto:` links

    /// The schemes other than `http(s)` that are linked. A message is only ever searched for these, each read by its
    /// own parser on top of the one generic reading (`URIReference`); another scheme (`tel:`, `sms:`) is one more case
    /// here and in its parser, never a new way of finding links.
    private enum LinkScheme: CaseIterable, Sendable {
        case xmpp
        case mailto

        var name: String {
            switch self {
            case .xmpp: return "xmpp"
            case .mailto: return "mailto"
            }
        }

        /// Where it leads when `candidate` reads as a link of this scheme.
        func url(for candidate: String) -> URL? {
            switch self {
            case .xmpp:
                // A link with no local part (`xmpp:chat.example.org?register`) is left as plain text on purpose.
                guard let parsed = XMPPLink.parse(candidate), parsed.hasLocalPart else { return nil }
                return URL(string: candidate)
            case .mailto:
                return MailtoLink.parse(candidate)?.url
            }
        }

        /// The step of the reading that gave up on `candidate` (nil when it reads as a link) and, for `xmpp:`, what it
        /// knew of the address at that point.
        func failure(of candidate: String) -> (word: String?, rejection: XMPPLink.Rejection?) {
            switch self {
            case .xmpp:
                let rejection = XMPPLink.rejection(of: candidate)
                return (rejection?.failure.rawValue, rejection)
            case .mailto:
                return (MailtoLink.failure(of: candidate)?.rawValue, nil)
            }
        }
    }

    /// What a character shows once the invisible parts are taken out; `nil` when nothing is left. Unicode format
    /// characters (zero-width spaces and joiners, direction marks, byte-order marks), the soft hyphen and control
    /// characters (escape, backspace, NUL) are invisible, so a link that carries one looks right and cannot be
    /// retyped faithfully.
    private static func visible(_ character: Character) -> Character? {
        let scalars = character.unicodeScalars
        let kept = scalars.filter { scalar in
            let category = scalar.properties.generalCategory
            return category != .format && category != .control
        }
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

    /// Whether `characters` has the scheme at `position`, whatever the case.
    private static func isScheme(_ scheme: LinkScheme, in characters: [Character], at position: Int) -> Bool {
        let prefix = Array(scheme.name + ":")
        guard position + prefix.count <= characters.count else { return false }
        for (offset, expected) in prefix.enumerated() where characters[position + offset].lowercased() != String(expected) {
            return false
        }
        return true
    }

    /// Where the first scheme of the table starts in a word, which it is, and whether a letter or a number touches it.
    private static func firstScheme(in characters: [Character], from first: Int) -> (scheme: LinkScheme, position: Int, touchesLetter: Bool)? {
        var position = first
        while position < characters.count {
            for scheme in LinkScheme.allCases where isScheme(scheme, in: characters, at: position) {
                let previous = position > first ? characters[position - 1] : nil
                return (scheme, position, previous.map { $0.isLetter || $0.isNumber } ?? false)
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

    /// Whether a word is a web address, which is never searched for other schemes.
    private static func isWebHead(_ characters: [Character], from first: Int) -> Bool {
        let head = String(characters[first...].prefix(8)).lowercased()
        return head.hasPrefix("http://") || head.hasPrefix("https://") || head.hasPrefix("www.")
    }

    /// The `xmpp:` or `mailto:` link in a word: at its start or after something that is not a letter or a number, with
    /// invisible characters left out of what is checked and of the address that is built, and so out of the tap. A
    /// word that is a web address is never searched.
    private static func schemeLink(in text: String, word: Range<String.Index>) -> Link? {
        guard text[word].utf8.contains(UInt8(ascii: ":")), let (characters, origins) = visibleCharacters(in: text, word: word) else {
            return nil
        }
        var first = 0
        while first < characters.count, leadingPunctuation.contains(characters[first]) { first += 1 }
        guard characters.count - first <= maxLinkLength, !isWebHead(characters, from: first) else { return nil }
        guard let found = firstScheme(in: characters, from: first), !found.touchesLetter else { return nil }
        let end = addressEnd(in: characters, from: found.position)
        guard let url = found.scheme.url(for: String(characters[found.position..<end])) else { return nil }
        return Link(range: origins[found.position]..<text.index(after: origins[end - 1]), url: url)
    }

    /// Why a message that mentions `xmpp:` or `mailto:` has no link for it, as one line for the diagnostics log, or
    /// `nil` when it has nothing that looks like one. It describes the first address without quoting it: the scheme,
    /// its length, the step of the reading that gave up, its shape (letters and digits counted, punctuation as it is),
    /// the shape of the parts that were read and the character that was refused with where it is, and every
    /// character that is not plain printable ASCII, with where it is.
    public static func xmppLinkDiagnosis(in text: String) -> String? {
        guard text.utf8.count <= maxSplitLength, text.contains(":") else { return nil }
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            // A word that is a link, or a web address, has nothing to explain.
            guard start < index, links(in: String(text[start..<index])).isEmpty,
                let line = schemeDiagnosis(of: text[start..<index])
            else { continue }
            return line
        }
        return nil
    }

    /// What the log says about an `xmpp:` address that is not a link, apart from its length: the step that gave up and
    /// the shape of what was read, never the text. It is what `xmppLinkDiagnosis` gives for the address and what a tap
    /// on an unreadable link logs, so both read the same.
    public static func xmppRejectionDetail(of text: String) -> String {
        let rejection = XMPPLink.rejection(of: text)
        return detail(of: text, failure: rejection?.failure.rawValue, rejection: rejection).joined(separator: " ")
    }

    private static func detail(of candidate: String, failure: String?, rejection: XMPPLink.Rejection?) -> [String] {
        var parts = ["failure=\(failure ?? "none")", "shape=\(shape(of: candidate))"]
        if let rejection {
            if let user = rejection.user { parts.append("user=\(shape(of: user))") }
            if let domain = rejection.domain { parts.append("domain=\(shape(of: domain))") }
            if let query = rejection.query { parts.append("query=\(shape(of: query))") }
            if let scalar = rejection.scalar, let offset = rejection.offset {
                parts.append("rejected=U+\(String(scalar.value, radix: 16, uppercase: true).leftPadded(to: 4))@\(offset)")
                if let part = rejection.part { parts.append("in=\(part)") }
            }
        }
        return parts
    }

    /// The outline of a piece of text for the logs: runs of ASCII letters (`L4`) and digits (`D3`), other printable
    /// ASCII as it is and everything else as its code point (`<200B>`). `xmpp:room@host.org` reads `L4:L4@L4.L3`.
    public static func shape(of text: String, limit: Int = 120) -> String {
        var outline = ""
        var kind: Character?
        var run = 0
        var cut = false
        func flush() {
            if let kind { outline += "\(kind)\(run)" }
            kind = nil
            run = 0
        }
        for scalar in text.unicodeScalars {
            guard outline.count < limit else {
                cut = true
                break
            }
            let current: Character? = scalar.isASCII ? (scalar.properties.isAlphabetic ? "L" : (("0"..."9").contains(Character(scalar)) ? "D" : nil)) : nil
            if let current {
                if current != kind { flush() }
                kind = current
                run += 1
            } else {
                flush()
                outline += scalar.isASCII && scalar.value >= 0x20 && scalar.value < 0x7F
                    ? String(scalar) : "<" + String(scalar.value, radix: 16, uppercase: true).leftPadded(to: 4) + ">"
            }
        }
        flush()
        return cut || outline.count > limit ? String(outline.prefix(limit)) + "…" : outline
    }

    private static func schemeDiagnosis(of word: Substring) -> String? {
        guard word.utf8.contains(UInt8(ascii: ":")) else { return nil }
        let scalars = Array(word.unicodeScalars)
        guard scalars.count <= maxLinkLength + 64 else { return nil }
        let text = String(word)
        guard let (characters, _) = visibleCharacters(in: text, word: text.startIndex..<text.endIndex),
            let found = firstScheme(in: characters, from: 0)
        else { return nil }
        var first = 0
        while first < characters.count, leadingPunctuation.contains(characters[first]) { first += 1 }
        guard !isWebHead(characters, from: first) else { return nil }
        let end = addressEnd(in: characters, from: found.position)
        let candidate = String(characters[found.position..<end])
        let (failure, rejection) = found.scheme.failure(of: candidate)
        // A link with no local part is left as plain text on purpose, so there is nothing to explain.
        if failure == nil, found.scheme == .xmpp, let parsed = XMPPLink.parse(candidate), !parsed.hasLocalPart { return nil }
        var odd: [String] = []
        for (position, scalar) in scalars.enumerated() where !(scalar.isASCII && scalar.value >= 0x20 && scalar.value < 0x7F) {
            guard odd.count < 8 else { break }
            odd.append("U+" + String(scalar.value, radix: 16, uppercase: true).leftPadded(to: 4) + "@\(position)")
        }
        let checks =
            [
                "length=\(scalars.count)",
                "candidate=\(candidate.unicodeScalars.count)",
                "touchesLetter=\(found.touchesLetter)",
                "parsed=\(failure == nil)",
                "url=\(URL(string: candidate) != nil)",
            ] + detail(of: candidate, failure: failure, rejection: rejection) + ["unusual=[\(odd.joined(separator: ","))]"]
        return found.scheme.name + ": " + checks.joined(separator: " ")
    }
}

private extension String {
    func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}
