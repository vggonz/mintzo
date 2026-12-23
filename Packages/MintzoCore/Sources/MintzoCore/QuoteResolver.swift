import Foundation

/// Finds the message a quoted passage came from. A quote written by another client (lines starting with `>`) carries
/// only text, not the id of the message it answers, so the original is looked for by what it says.
public enum QuoteResolver {
    public struct Candidate: Sendable, Equatable {
        public let id: Int64
        public let body: String

        public init(id: Int64, body: String) {
            self.id = id
            self.body = body
        }
    }

    /// How closely a message said what the quote says, from the strictest to the loosest.
    public enum Tier: String, Sendable, Equatable {
        /// The whole text of the message.
        case exact
        /// The quote was cut short at the end ("…") and the message starts with it.
        case start
        /// The quote was cut short at the start ("…") and the message ends with it.
        case end
        /// The quote is a stretch from the middle of the message.
        case contained
        /// As `contained` once punctuation, symbols and spaces are left out on both sides.
        case loose
    }

    public struct Match: Sendable, Equatable {
        public let id: Int64
        public let tier: Tier
    }

    /// A quote shorter than this only matches a message that says exactly that, so "ok" does not link to any message
    /// that merely contains those letters.
    public static let minimumContainedLength = 3
    /// The least letters and digits a quote needs to be matched with punctuation left out: without it a short
    /// phrase would match nearly everything.
    public static let minimumLooseLength = 6
    private static let maxQuoteLength = 2_000
    /// How much of a message is read when comparing: the work stays bounded for a hostile one.
    private static let maxCandidateLength = 50_000

    /// The id of the message the quote came from, among `candidates` (the messages before the one that quotes, newest
    /// first), or `nil` when none says that. See `resolve`.
    public static func match(quote: String, candidates: [Candidate]) -> Int64? {
        resolve(quote: quote, candidates: candidates)?.id
    }

    /// The message the quote came from and how closely it says it. A stricter tier wins over a looser one, and a
    /// newer message over an older one within a tier. A quote that begins or ends with "…" (or "...", "[...]") was cut
    /// short by the client that wrote it; the marks, quotation marks around it, case, accents, typographic
    /// punctuation and invisible characters do not get in the way.
    public static func resolve(quote: String, candidates: [Candidate]) -> Match? {
        let whole = fold(String(quote.prefix(maxQuoteLength)))
        let edges = stripEdges(of: whole)
        let core = edges.core
        guard !core.isEmpty else { return nil }

        let forms = candidates.map { (id: $0.id, texts: texts(of: $0.body)) }
        func first(_ test: (String) -> Bool) -> Int64? {
            forms.first(where: { $0.texts.contains(where: test) })?.id
        }

        for wanted in [whole, core] {
            if let id = first({ $0 == wanted }) { return Match(id: id, tier: .exact) }
        }
        guard core.count >= minimumContainedLength else { return nil }
        if edges.cutEnd, !edges.cutStart, let id = first({ $0.hasPrefix(core) }) { return Match(id: id, tier: .start) }
        if edges.cutStart, !edges.cutEnd, let id = first({ $0.hasSuffix(core) }) { return Match(id: id, tier: .end) }
        for wanted in [whole, core] {
            if let id = first({ $0.contains(wanted) }) { return Match(id: id, tier: .contained) }
        }

        let loose = lettersAndDigits(core)
        guard loose.count >= minimumLooseLength else { return nil }
        if let id = first({ lettersAndDigits($0).contains(loose) }) { return Match(id: id, tier: .loose) }
        return nil
    }

    /// The words of the quote worth looking up in a full-text index: whole words (not the first and last, which may
    /// have been cut in the middle) made of letters and digits only, the longest first. Empty when the quote has none.
    public static func searchWords(of quote: String, limit: Int = 8) -> [String] {
        let core = stripEdges(of: fold(String(quote.prefix(maxQuoteLength)))).core
        let words = core.split(separator: " ").map(String.init)
        let inner = words.count >= 4 ? Array(words.dropFirst().dropLast()) : words
        let usable = inner.filter { word in word.count >= 3 && word.allSatisfy { $0.isLetter || $0.isNumber } }
        return Array(usable.sorted { $0.count > $1.count }.prefix(limit))
    }

    /// What a quote looks like, without what it says, for a diagnostics log: its size, the first and last character
    /// when they are not a letter or a digit (the marks a client adds around a quote), and how many characters are
    /// not ASCII or are invisible.
    public static func shape(of quote: String) -> String {
        func edge(_ scalar: Unicode.Scalar?) -> String {
            guard let scalar else { return "-" }
            if scalar.properties.isAlphabetic { return "a" }
            if scalar.properties.numericType != nil { return "0" }
            return "U+" + String(scalar.value, radix: 16, uppercase: true)
        }
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars
        let lines = quote.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
        let nonASCII = quote.unicodeScalars.filter { !$0.isASCII }.count
        let invisible = quote.unicodeScalars.filter { isInvisible($0) }.count
        return "len=\(quote.count) lines=\(lines) first=\(edge(trimmed.first)) last=\(edge(trimmed.last)) "
            + "nonASCII=\(nonASCII) invisible=\(invisible)"
    }

    /// What someone quoting the message may have copied: its own text without the quotes it carries, the whole body,
    /// or the text without styling marks. The ones that turn out the same are compared once.
    private static func texts(of body: String) -> [String] {
        let body = body.utf8.count > maxCandidateLength ? String(body.prefix(maxCandidateLength)) : body
        var forms: [String] = []
        for form in [MessageText.withoutQuotes(body), body, MessageText.summary(body)] where !forms.contains(form) {
            forms.append(form)
        }
        return forms.map(fold)
    }

    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isWhitespace { return false }
        switch scalar.properties.generalCategory {
        case .format, .control, .privateUse, .surrogate, .unassigned: return true
        default: return false
        }
    }

    /// The text in a form to compare: lowercase, without accents, typographic quotes, dashes and ellipses as plain
    /// ones, invisible characters dropped, and every run of whitespace (no-break spaces and line breaks included)
    /// reduced to one space, with none at either end.
    private static func fold(_ text: String) -> String {
        var plain = String.UnicodeScalarView()
        var pendingSpace = false
        var needsFolding = false
        func emit(_ scalar: Unicode.Scalar) {
            if pendingSpace {
                if !plain.isEmpty { plain.append(" ") }
                pendingSpace = false
            }
            plain.append(scalar)
        }
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 9...13, 32: pendingSpace = true
            case 0..<9, 14..<32, 127: break
            case 65...90: emit(Unicode.Scalar(scalar.value + 32)!)
            case 0..<128: emit(scalar)
            case 0x2018...0x201B, 0x02BC, 0x2032, 0x00B4: emit("'")
            case 0x201C...0x201F, 0x00AB, 0x00BB, 0x2033, 0x2039, 0x203A: emit("\"")
            case 0x2010...0x2015, 0x2212: emit("-")
            case 0x2026: "...".unicodeScalars.forEach(emit)
            default:
                if scalar.properties.isWhitespace {
                    pendingSpace = true
                } else if !isInvisible(scalar) {
                    emit(scalar)
                    needsFolding = true
                }
            }
        }
        let result = String(plain)
        guard needsFolding else { return result }
        return result.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The quote without what a client puts around the text it cut out of a message: ellipses ("...", "[...]") and
    /// quotation marks, and whether an ellipsis was at the start or at the end.
    private static func stripEdges(of text: String) -> (core: String, cutStart: Bool, cutEnd: Bool) {
        var rest = Substring(text)
        var cutStart = false
        var cutEnd = false
        var changed = true
        while changed {
            changed = false
            while rest.first == " " { rest = rest.dropFirst(); changed = true }
            while rest.last == " " { rest = rest.dropLast(); changed = true }
            for mark in ["[...]", "(...)"] {
                if rest.hasPrefix(mark) { rest = rest.dropFirst(mark.count); cutStart = true; changed = true }
                if rest.hasSuffix(mark) { rest = rest.dropLast(mark.count); cutEnd = true; changed = true }
            }
            let leadingDots = rest.prefix { $0 == "." }.count
            if leadingDots >= 2 { rest = rest.dropFirst(leadingDots); cutStart = true; changed = true }
            let trailingDots = rest.reversed().prefix { $0 == "." }.count
            if trailingDots >= 2 { rest = rest.dropLast(trailingDots); cutEnd = true; changed = true }
            if let first = rest.first, first == "\"" || first == "'", rest.count > 1 { rest = rest.dropFirst(); changed = true }
            if let last = rest.last, last == "\"" || last == "'", rest.count > 1 { rest = rest.dropLast(); changed = true }
        }
        return (String(rest), cutStart, cutEnd)
    }

    private static func lettersAndDigits(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
            kept.append(scalar)
        }
        return String(kept)
    }
}
