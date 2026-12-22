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

    /// A quote shorter than this only matches a message that says exactly that, so "ok" does not link to any message
    /// that merely contains those letters.
    public static let minimumContainedLength = 3
    private static let maxQuoteLength = 2_000
    private static let ellipsis = "…"

    /// The id of the message the quote came from, among `candidates` (the messages before the one that quotes, newest
    /// first), or `nil` when none says that. An exact match wins over one that only contains the quote, and a newer
    /// message over an older one. A quote ending in "…" was cut short by the client that wrote it, so it matches the
    /// start of a message.
    public static func match(quote: String, candidates: [Candidate]) -> Int64? {
        var wanted = normalize(String(quote.prefix(maxQuoteLength)))
        let wasCut = wanted.hasSuffix(ellipsis)
        if wasCut { wanted = normalize(String(wanted.dropLast())) }
        guard !wanted.isEmpty else { return nil }

        let forms = candidates.map { (id: $0.id, texts: texts(of: $0.body)) }
        if let hit = forms.first(where: { $0.texts.contains(wanted) }) { return hit.id }
        guard wanted.count >= minimumContainedLength else { return nil }
        if wasCut, let hit = forms.first(where: { $0.texts.contains { $0.hasPrefix(wanted) } }) { return hit.id }
        return forms.first(where: { $0.texts.contains { $0.contains(wanted) } })?.id
    }

    /// What someone quoting the message may have copied: its own text without the quotes it carries, the whole body,
    /// or the text without styling marks.
    private static func texts(of body: String) -> [String] {
        [MessageText.withoutQuotes(body), body, MessageText.summary(body)].map(normalize)
    }

    /// Lowercase, with every run of whitespace (line breaks included) reduced to one space.
    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
