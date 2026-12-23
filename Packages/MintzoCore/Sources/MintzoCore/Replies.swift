import Foundation

/// The text a reply carries for clients that do not know replies (XEP-0461 with fallback, XEP-0428): a quote of the
/// message that is answered, in front of the reply's own text.
public enum ReplyFallback {
    private static let maxLines = 4
    private static let maxLength = 300

    /// For example `"> Anna wrote:\n> We should bake a cake\n"`. Long messages are cut short.
    public static func quote(author: String, text: String) -> String {
        let name = author.components(separatedBy: .newlines).joined(separator: " ")
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        var cut = false
        if lines.count > maxLines {
            lines = Array(lines.prefix(maxLines))
            cut = true
        }
        var quoted = lines.joined(separator: "\n")
        if quoted.count > maxLength {
            quoted = String(quoted.prefix(maxLength))
            cut = true
        }
        if cut { quoted += "…" }
        let body = quoted.components(separatedBy: "\n").map { "> \($0)" }.joined(separator: "\n")
        return "> \(name) wrote:\n\(body)\n"
    }

    /// The length of a quote as XEP-0428 counts it: in Unicode code points.
    public static func length(of quote: String) -> Int { quote.unicodeScalars.count }

    /// Splits a received body into the quote and the reply's own text. `start` and `end` are code point positions.
    /// Only a quote at the very start is taken out, and only when it looks like one: the range comes from an
    /// element that may sit in the clear next to an encrypted body, and must not be able to hide what was written.
    public static func split(body: String, start: Int, end: Int) -> (quote: String, text: String)? {
        let scalars = Array(body.unicodeScalars)
        guard start == 0, end > start, end <= scalars.count else { return nil }
        let quote = String(String.UnicodeScalarView(scalars[start..<end]))
        let lines = quote.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard !lines.isEmpty, lines.allSatisfy({ $0.hasPrefix(">") }) else { return nil }
        return (quote, String(String.UnicodeScalarView(scalars[end...])))
    }

    /// The quoted author and text, for showing a reply whose message is not in the history.
    public static func parse(quote: String) -> (author: String?, text: String) {
        var lines = quote.components(separatedBy: .newlines).map { line -> String in
            guard line.hasPrefix(">") else { return line }
            let rest = line.dropFirst()
            return String(rest.hasPrefix(" ") ? rest.dropFirst() : rest)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        let author = takeAuthor(from: &lines)
        return (author, lines.joined(separator: "\n"))
    }

    /// How to name the author of a quote in a one-to-one chat. Only two people talk there, so an address written by
    /// another client (`anna@example.org`, or with a resource) is replaced by the name the contact goes by, or by
    /// `myName` for the account's own address. Any other author is returned as it is; in a room the address (or
    /// nickname) is what tells people apart, so this is not meant for rooms.
    public static func displayAuthor(
        _ author: String, peerJid: String, peerName: String, myJid: String, myName: String
    ) -> String {
        let address = (author.split(separator: "/", maxSplits: 1).first.map(String.init) ?? author).lowercased()
        if address == peerJid.lowercased() { return peerName }
        if address == myJid.lowercased() { return myName }
        return author
    }

    /// Removes a leading "Anna wrote:" line and returns the name in it.
    static func takeAuthor(from lines: inout [String]) -> String? {
        guard let first = lines.first, first.hasSuffix(" wrote:"), first.count > " wrote:".count else { return nil }
        lines.removeFirst()
        return String(first.dropLast(" wrote:".count))
    }
}

/// The message a reply answers, ready to be shown above it.
public struct ReplyContext: Sendable, Equatable {
    /// The message in this conversation's history; `nil` when it is not there (older than what was fetched).
    public var targetMessageId: Int64?
    public var isFromMe: Bool
    /// Nickname, or address, of the author. For a message that is not in the history, what the quote said.
    public var author: String?
    public var text: String
    public var isRetracted: Bool
    public var hasAttachment: Bool

    /// How much of the answered message is read for the preview, which shows two lines of it. The whole of a huge
    /// message would be styled and searched again each time the chat is read.
    public static let maxTextLength = 2_000

    public init(
        targetMessageId: Int64? = nil, isFromMe: Bool = false, author: String? = nil, text: String = "",
        isRetracted: Bool = false, hasAttachment: Bool = false
    ) {
        self.targetMessageId = targetMessageId
        self.isFromMe = isFromMe
        self.author = author
        self.text = text
        self.isRetracted = isRetracted
        self.hasAttachment = hasAttachment
    }
}

extension InboundMessage {
    /// Takes the compatibility quote out of the text of a reply and keeps it with the reply.
    mutating func splitReplyFallback() {
        guard encryption == nil, !isTombstone, var reply, let start = reply.fallbackStart, let end = reply.fallbackEnd,
              let body, let parts = ReplyFallback.split(body: body, start: start, end: end)
        else { return }
        reply.quote = parts.quote
        self.reply = reply
        self.body = parts.text
    }
}
