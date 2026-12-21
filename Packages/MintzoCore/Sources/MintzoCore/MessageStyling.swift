import Foundation

/// The inline styles of a message (XEP-0393 spans): `*strong*`, `_emphasis_`, `~strike~` and `` `monospace` ``.
///
/// A span runs between two identical directives on one line. The opening one sits at the start of the line, after
/// whitespace or after another opening directive, and is not followed by whitespace; the closing one is not preceded
/// by whitespace; some text lies between them. A span ends at the first directive that can close it. Spans nest, but
/// the content of a monospace span is left alone. Directives that break these rules are plain text.
public enum MessageStyling {
    public struct Style: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let strong = Style(rawValue: 1)
        public static let emphasis = Style(rawValue: 2)
        public static let strike = Style(rawValue: 4)
        public static let monospace = Style(rawValue: 8)
    }

    /// A stretch of a text with one combination of styles. The directives of a span belong to it, so the text can be
    /// shown as written and still look styled.
    public struct Run: Sendable, Equatable {
        public let range: Range<String.Index>
        public let style: Style
    }

    /// Longer texts are left unstyled: the work stays bounded for a hostile message.
    private static let maxStyledLength = 20_000

    private static let styles: [Style] = [.strong, .emphasis, .strike, .monospace]
    private static let monospaceKind = 3

    /// The styled stretches of `text`, in order and without overlaps. A stretch inside nested spans carries all of
    /// their styles. Plain stretches are not listed.
    public static func runs(in text: String) -> [Run] {
        guard mayBeStyled(text) else { return [] }
        let characters = Array(text)
        let spans = spans(in: characters)
        guard !spans.isEmpty else { return [] }
        var styleAt = [Style](repeating: [], count: characters.count)
        for span in spans {
            for position in span.open...span.close { styleAt[position].formUnion(span.style) }
        }
        let indices = Array(text.indices) + [text.endIndex]
        var runs: [Run] = []
        var position = 0
        while position < characters.count {
            let style = styleAt[position]
            if style.isEmpty {
                position += 1
                continue
            }
            var end = position + 1
            while end < characters.count, styleAt[end] == style { end += 1 }
            runs.append(Run(range: indices[position]..<indices[end], style: style))
            position = end
        }
        return runs
    }

    /// `text` without the directives of its spans, for the places that show one plain line.
    public static func unstyled(_ text: String) -> String {
        guard mayBeStyled(text) else { return text }
        let characters = Array(text)
        let spans = spans(in: characters)
        guard !spans.isEmpty else { return text }
        var removed = [Bool](repeating: false, count: characters.count)
        for span in spans {
            removed[span.open] = true
            removed[span.close] = true
        }
        var result = ""
        for (position, character) in characters.enumerated() where !removed[position] { result.append(character) }
        return result
    }

    private struct Span {
        let open: Int
        let close: Int
        let style: Style
    }

    private static func mayBeStyled(_ text: String) -> Bool {
        text.utf8.count <= maxStyledLength
            && text.utf8.contains { $0 == 0x2A || $0 == 0x5F || $0 == 0x7E || $0 == 0x60 }
    }

    private static func kind(of character: Character) -> Int? {
        switch character {
        case "*": 0
        case "_": 1
        case "~": 2
        case "`": 3
        default: nil
        }
    }

    private static func spans(in characters: [Character]) -> [Span] {
        let count = characters.count
        // For each directive, the first position from here on where it can close a span. Looking it up is constant
        // time, so the whole text is read a bounded number of times however many directives it holds.
        var nextClose = [[Int]](repeating: [Int](repeating: count, count: count + 2), count: styles.count)
        for position in stride(from: count - 1, through: 0, by: -1) {
            for directive in 0..<styles.count { nextClose[directive][position] = nextClose[directive][position + 1] }
            if let directive = kind(of: characters[position]), position > 0, !characters[position - 1].isWhitespace {
                nextClose[directive][position] = position
            }
        }
        // Where the run of identical characters that starts at a position ends: a span needs some text between its
        // directives, and a row of the same directive (`***`) is not text.
        var runEnd = [Int](repeating: count, count: count + 1)
        for position in stride(from: count - 1, through: 0, by: -1) {
            let continues = position + 1 < count && characters[position + 1] == characters[position]
            runEnd[position] = continues ? runEnd[position + 1] : position + 1
        }
        var canOpen = [Bool](repeating: false, count: count)
        for position in 0..<count {
            guard let directive = kind(of: characters[position]), position + 1 < count,
                !characters[position + 1].isWhitespace
            else { continue }
            if position == 0 || characters[position - 1].isWhitespace {
                canOpen[position] = true
            } else if let previous = kind(of: characters[position - 1]), previous != directive, canOpen[position - 1] {
                canOpen[position] = true
            }
        }

        var spans: [Span] = []
        func parse(_ start: Int, _ end: Int, depth: Int) {
            var position = start
            while position < end {
                guard canOpen[position], let directive = kind(of: characters[position]) else {
                    position += 1
                    continue
                }
                let close = nextClose[directive][runEnd[position] + 1]
                guard close < end else {
                    position += 1
                    continue
                }
                spans.append(Span(open: position, close: close, style: styles[directive]))
                if directive != monospaceKind, depth < styles.count { parse(position + 1, close, depth: depth + 1) }
                position = close + 1
            }
        }
        var lineStart = 0
        for position in 0...count where position == count || characters[position].isNewline {
            parse(lineStart, position, depth: 0)
            lineStart = position + 1
        }
        return spans
    }
}
