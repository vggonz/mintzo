import Foundation

/// Mentions of people in the text of a message: `@nickname`, completed while it is typed and found again when it is
/// shown or when deciding whether a message names the user. Nothing here depends on how a mention travels: it is text.
public enum Mentions {
    /// A mention being typed: the `@` and what follows it, up to the caret.
    public struct Query: Equatable, Sendable {
        /// From the `@` to the caret, in UTF-16 units (what the text view counts in).
        public var range: NSRange
        /// What follows the `@`; empty right after typing it.
        public var text: String

        public init(range: NSRange, text: String) {
            self.range = range
            self.text = text
        }
    }

    /// A longer word after `@` is not a nickname being typed.
    private static let maxQueryLength = 40
    /// A bare nickname (without `@`) shorter than this is too common a word to count as a mention.
    private static let minBareLength = 3

    private static func isWhitespace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0xA0
    }

    /// Characters that may stand right before an `@` that starts a mention: whitespace or an opening mark. An `@` that
    /// follows a letter is part of an address (`anna@example.org`).
    private static func mayPrecedeMention(_ unit: UInt16) -> Bool {
        if isWhitespace(unit) { return true }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return "([{\"'¿¡«“‘".unicodeScalars.contains(scalar)
    }

    /// The mention being typed at `caret` (a UTF-16 offset), or `nil` when the caret is not at the end of one: a word
    /// that goes on after the caret is not a mention being completed.
    public static func query(in text: String, caret: Int) -> Query? {
        let units = Array(text.utf16)
        guard caret >= 0, caret <= units.count else { return nil }
        if caret < units.count, isWordUnit(units[caret]) { return nil }
        var position = caret
        while position > 0 {
            let unit = units[position - 1]
            if isWhitespace(unit) || caret - position >= maxQueryLength { return nil }
            if unit == 0x40 {
                let start = position - 1
                if start > 0, !mayPrecedeMention(units[start - 1]) { return nil }
                let typed = String(decoding: units[position..<caret], as: UTF16.self)
                return Query(range: NSRange(location: start, length: caret - start), text: typed)
            }
            position -= 1
        }
        return nil
    }

    /// `text` with the mention being typed replaced by the whole one, and where the caret goes (a UTF-16 offset). A
    /// space follows it unless there is whitespace already; a space or tab that was there is stepped over.
    public static func complete(_ query: Query, with nickname: String, in text: String) -> (text: String, caret: Int) {
        var units = Array(text.utf16)
        let start = min(max(query.range.location, 0), units.count)
        let end = min(start + max(query.range.length, 0), units.count)
        let spaceFollows = end < units.count && isWhitespace(units[end])
        let steppedOver = end < units.count && (units[end] == 0x20 || units[end] == 0x09 || units[end] == 0xA0)
        let inserted = Array("@\(nickname)\(spaceFollows ? "" : " ")".utf16)
        units.replaceSubrange(start..<end, with: inserted)
        return (String(decoding: units, as: UTF16.self), start + inserted.count + (steppedOver ? 1 : 0))
    }

    /// The nicknames that fit what has been typed after the `@`, those that start with it before those that only
    /// contain it, without regard to case or accents. `excluding` (one's own nickname) is left out.
    public static func candidates(
        matching typed: String, among nicknames: [String], excluding own: String? = nil, limit: Int = 8
    ) -> [String] {
        let needle = fold(typed)
        let ownFolded = own.map(fold)
        var prefixed: [String] = []
        var containing: [String] = []
        var seen = Set<String>()
        for nickname in nicknames.sorted(by: { fold($0) < fold($1) }) {
            let folded = fold(nickname)
            guard folded != ownFolded, seen.insert(folded).inserted else { continue }
            if needle.isEmpty || folded.hasPrefix(needle) {
                prefixed.append(nickname)
            } else if folded.contains(needle) {
                containing.append(nickname)
            }
        }
        return Array((prefixed + containing).prefix(limit))
    }

    /// Where `text` mentions one of `nicknames`: `@nickname`, or, with `allowBare`, the nickname alone as a word. A
    /// match never ends in the middle of a word, and where several nicknames fit the longest wins.
    public static func ranges(
        of nicknames: [String], in text: String, allowBare: Bool = false
    ) -> [Range<String.Index>] {
        let names = Set(nicknames.filter { !$0.isEmpty && !$0.contains(where: \.isNewline) })
            .sorted { $0.count > $1.count }
        guard !names.isEmpty, text.utf8.count <= 20_000 else { return [] }
        var found: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let isAt = character == "@"
            let startsWord = index == text.startIndex
                || !(isWordCharacter(text[text.index(before: index)]) || text[text.index(before: index)] == "@")
            guard isAt ? mayStartMention(in: text, at: index) : (allowBare && startsWord) else {
                index = text.index(after: index)
                continue
            }
            let nameStart = isAt ? text.index(after: index) : index
            var matched: String.Index?
            for name in names where isAt || name.count >= minBareLength {
                guard let end = text.index(nameStart, offsetBy: name.count, limitedBy: text.endIndex),
                    text[nameStart..<end].compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame,
                    end == text.endIndex || !isWordCharacter(text[end])
                else { continue }
                matched = end
                break
            }
            if let matched {
                found.append(index..<matched)
                index = matched
            } else {
                index = text.index(after: index)
            }
        }
        return found
    }

    /// Whether `text` mentions `nickname`, written `@nickname` or, for a nickname long enough not to be an everyday
    /// word, on its own.
    public static func isMentioned(_ nickname: String, in text: String) -> Bool {
        !ranges(of: [nickname], in: text, allowBare: true).isEmpty
    }

    private static func mayStartMention(in text: String, at index: String.Index) -> Bool {
        guard index > text.startIndex else { return true }
        let before = text[text.index(before: index)]
        return before.utf16.count == 1 && before.utf16.first.map(mayPrecedeMention) == true
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    private static func isWordUnit(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "_"
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
