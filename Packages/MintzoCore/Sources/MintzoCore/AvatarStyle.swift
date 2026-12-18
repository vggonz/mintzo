import Foundation

/// Deterministic placeholder avatar: initials plus a palette slot derived from a stable seed
/// (usually the bare JID), so a contact keeps the same color across launches and devices.
public struct AvatarStyle: Sendable, Equatable {
    public static let paletteSize = 12

    public let initials: String
    public let paletteIndex: Int

    public init(name: String, seed: String) {
        self.initials = Self.initials(from: name)
        self.paletteIndex = Self.paletteIndex(for: seed)
    }

    /// Up to two initials. A JID contributes its local part only.
    public static func initials(from name: String) -> String {
        let source = name.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? name
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "._-+/"))
        let words = source.components(separatedBy: separators).filter { !$0.isEmpty }
        let letters = words.prefix(2).compactMap { $0.first.map { String($0).uppercased() } }
        return letters.isEmpty ? "?" : letters.joined()
    }

    /// FNV-1a, because `Hasher` is randomly seeded per process.
    public static func paletteIndex(for seed: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in seed.lowercased().utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int(hash % UInt64(paletteSize))
    }
}
