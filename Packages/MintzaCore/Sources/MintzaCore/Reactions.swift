import Foundation

/// XEP-0444 (Message Reactions) rules, independent of the XML transport.
public enum ReactionRules {
    /// Defensive cap on distinct emojis per sender and message.
    public static let maxEmojisPerSender = 20

    /// A valid emoji is a single grapheme containing an emoji scalar.
    /// Excludes bare digits, `#` and `*` (which Unicode flags as `isEmoji`).
    public static func isValidEmoji(_ value: String) -> Bool {
        guard value.count == 1 else { return false }
        let scalars = value.unicodeScalars
        if scalars.contains(where: { $0.properties.isEmojiPresentation }) { return true }
        let hasVariationSelector = scalars.contains { $0.value == 0xFE0F }
        return hasVariationSelector && (scalars.first?.properties.isEmoji ?? false)
    }

    /// Normalizes received input: drops invalid values and duplicates, preserving order, up to the cap.
    public static func normalize(_ emojis: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for emoji in emojis where isValidEmoji(emoji) && seen.insert(emoji).inserted {
            result.append(emoji)
            if result.count == maxEmojisPerSender { break }
        }
        return result
    }
}

/// Reaction summary for a message, ready to render as chips.
public struct ReactionSummary: Sendable, Equatable, Identifiable {
    public var id: String { emoji }
    public let emoji: String
    public let count: Int
    public let reactedByMe: Bool

    public init(emoji: String, count: Int, reactedByMe: Bool) {
        self.emoji = emoji
        self.count = count
        self.reactedByMe = reactedByMe
    }

    /// Aggregates records ordered by reaction count and, on ties, by the oldest reaction.
    public static func aggregate(_ records: [ReactionRecord], myKey: String) -> [ReactionSummary] {
        struct Bucket { var count = 0; var mine = false; var first = Date.distantFuture }
        var buckets: [String: Bucket] = [:]
        for record in records {
            var bucket = buckets[record.emoji] ?? Bucket()
            bucket.count += 1
            bucket.mine = bucket.mine || record.senderKey == myKey
            bucket.first = min(bucket.first, record.reactedAt)
            buckets[record.emoji] = bucket
        }
        return buckets
            .sorted { lhs, rhs in
                if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
                if lhs.value.first != rhs.value.first { return lhs.value.first < rhs.value.first }
                return lhs.key < rhs.key
            }
            .map { ReactionSummary(emoji: $0.key, count: $0.value.count, reactedByMe: $0.value.mine) }
    }
}

/// Message a reaction points to: `id` in 1:1 chats, `stanza-id` in MUC (XEP-0444).
public enum ReactionTarget: Sendable, Equatable {
    case stanzaId(String)
    case serverId(String)
}
