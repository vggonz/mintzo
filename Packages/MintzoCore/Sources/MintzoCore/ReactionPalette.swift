import Foundation

/// The emojis offered when reacting to a message, chosen by the user.
public struct ReactionPalette: Sendable, Equatable {
    public static let defaultEmojis = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
    public static let maxCount = 8
    /// Offered in Settings for quick picking; the user can also type any other emoji.
    public static let suggestions = [
        "👍", "👎", "❤️", "😂", "🤣", "😮", "😢", "🙏", "😍", "😘", "😎", "🤔",
        "😅", "😭", "😡", "🥳", "🎉", "🔥", "💯", "👏", "🙌", "👀", "✅", "❌",
        "💔", "🤝", "😴", "🤯", "🫡", "🫶", "👌", "✨",
    ]

    public private(set) var emojis: [String]

    /// Invalid and repeated emojis are dropped and the list is cut to `maxCount`; an empty result is the default list.
    public init(_ emojis: [String]) {
        var seen = Set<String>()
        var kept: [String] = []
        for emoji in emojis {
            guard let clean = Self.normalize(emoji), seen.insert(clean).inserted else { continue }
            kept.append(clean)
            if kept.count == Self.maxCount { break }
        }
        self.emojis = kept.isEmpty ? Self.defaultEmojis : kept
    }

    public static let standard = ReactionPalette(defaultEmojis)

    /// One emoji, as it would be sent in a reaction (XEP-0444); `nil` for anything else.
    public static func normalize(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ReactionRules.isValidEmoji(trimmed) ? trimmed : nil
    }

    public var isFull: Bool { emojis.count >= Self.maxCount }
    public var isDefault: Bool { emojis == Self.defaultEmojis }

    public func contains(_ emoji: String) -> Bool {
        guard let clean = Self.normalize(emoji) else { return false }
        return emojis.contains(clean)
    }

    /// The palette with `text` at the end, or `nil` when it isn't an emoji, is already there or there is no room.
    public func adding(_ text: String) -> ReactionPalette? {
        guard let clean = Self.normalize(text), !emojis.contains(clean), !isFull else { return nil }
        return ReactionPalette(emojis + [clean])
    }

    /// The palette without `emoji`; the last one can't be removed.
    public func removing(_ emoji: String) -> ReactionPalette {
        guard emojis.count > 1 else { return self }
        return ReactionPalette(emojis.filter { $0 != emoji })
    }

    public func moving(from source: IndexSet, to destination: Int) -> ReactionPalette {
        var moved = emojis
        let picked = source.sorted().map { moved[$0] }
        for index in source.sorted().reversed() { moved.remove(at: index) }
        let offset = source.filter { $0 < destination }.count
        moved.insert(contentsOf: picked, at: max(0, min(moved.count, destination - offset)))
        return ReactionPalette(moved)
    }

    // MARK: Persistence

    public var encoded: Data? { try? JSONEncoder().encode(emojis) }

    /// A palette saved by `encoded`; anything unreadable gives the default one.
    public init(encoded: Data?) {
        let decoded = encoded.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        self.init(decoded)
    }
}
