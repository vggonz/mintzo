import Foundation

/// The formatting commands of the composer: they wrap the selected text in the directives of the styling the receiving
/// side reads (see `MessageStyling`), or take them off when they are already there.
public enum ComposerFormatting {
    public enum Mark: Character, CaseIterable, Sendable {
        case strong = "*"
        case emphasis = "_"
        case strike = "~"
        case monospace = "`"
    }

    /// The text after a command and what to leave selected (UTF-16 units, as the text view counts), so that another
    /// command can follow.
    public struct Edit: Equatable, Sendable {
        public var text: String
        public var selection: NSRange

        public init(text: String, selection: NSRange) {
            self.text = text
            self.selection = selection
        }
    }

    /// Applies `mark` to `selection`, or removes it when the whole selection (or what is right around it) already
    /// carries it. A span does not run over several lines and its directives may not touch blanks, so every line of
    /// the selection is marked on its own, without its leading and trailing blanks. `nil` when nothing is selected.
    public static func toggle(_ mark: Mark, in text: String, selection: NSRange) -> Edit? {
        guard selection.length > 0, let range = Range(selection, in: text) else { return nil }
        let cores = lines(in: range, of: text).compactMap { trimmed($0, in: text) }
        guard let firstCore = cores.first else { return nil }
        let directive = mark.rawValue

        if cores.count == 1, firstCore.lowerBound > text.startIndex, firstCore.upperBound < text.endIndex {
            let before = text.index(before: firstCore.lowerBound)
            if text[before] == directive, text[firstCore.upperBound] == directive,
                opensSpan(at: before, in: text), !closesInsideWord(at: firstCore.upperBound, in: text)
            {
                var output = String(text[..<before])
                let start = output.utf16.count
                output += text[firstCore]
                let end = output.utf16.count
                output += text[text.index(after: firstCore.upperBound)...]
                return Edit(text: output, selection: NSRange(location: start, length: end - start))
            }
        }

        let allMarked = cores.allSatisfy { isMarked(text[$0], with: directive) }
        var output = ""
        var cursor = text.startIndex
        var start: Int?
        var end = 0
        for core in cores {
            output += text[cursor..<core.lowerBound]
            if start == nil { start = output.utf16.count }
            if allMarked {
                output += text[text.index(after: core.lowerBound)..<text.index(before: core.upperBound)]
            } else if isMarked(text[core], with: directive) {
                output += text[core]
            } else {
                output += "\(directive)\(text[core])\(directive)"
            }
            end = output.utf16.count
            cursor = core.upperBound
        }
        output += text[cursor...]
        let location = start ?? 0
        return Edit(text: output, selection: NSRange(location: location, length: end - location))
    }

    /// Whether a directive at `index` could open a span: it starts the text or follows whitespace or an opening mark,
    /// so the `_` of `snake_case_name` is not one.
    private static func opensSpan(at index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else { return true }
        let previous = text[text.index(before: index)]
        return previous.isWhitespace || "([{\"'¿¡«“‘".contains(previous)
    }

    /// Whether a word goes on right after the directive at `index`, which then is not a closing one.
    private static func closesInsideWord(at index: String.Index, in text: String) -> Bool {
        let next = text.index(after: index)
        guard next < text.endIndex else { return false }
        return text[next].isLetter || text[next].isNumber
    }

    /// The lines a range covers, each cut to the range, without their line breaks.
    private static func lines(in range: Range<String.Index>, of text: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        var lineStart = range.lowerBound
        var index = range.lowerBound
        while index < range.upperBound {
            if text[index].isNewline {
                result.append(lineStart..<index)
                lineStart = text.index(after: index)
            }
            index = text.index(after: index)
        }
        result.append(lineStart..<range.upperBound)
        return result
    }

    /// `range` without the blanks at its ends; `nil` when nothing else is left.
    private static func trimmed(_ range: Range<String.Index>, in text: String) -> Range<String.Index>? {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, text[lower].isWhitespace { lower = text.index(after: lower) }
        while lower < upper, text[text.index(before: upper)].isWhitespace { upper = text.index(before: upper) }
        return lower < upper ? lower..<upper : nil
    }

    /// Whether `text` is already a span of `directive`: it begins and ends with it, with something else between.
    private static func isMarked(_ text: Substring, with directive: Character) -> Bool {
        guard text.count >= 3, text.first == directive, text.last == directive else { return false }
        return text.dropFirst().dropLast().contains { $0 != directive && !$0.isWhitespace }
    }
}
