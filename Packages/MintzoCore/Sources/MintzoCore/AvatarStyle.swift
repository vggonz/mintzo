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

    /// A palette color as hue, saturation and brightness, each from 0 to 1.
    public struct Swatch: Sendable, Equatable {
        public let hue: Double
        public let saturation: Double
        public let brightness: Double
    }

    public static let paletteSaturation = 0.55
    public static let paletteBrightness = 0.75
    /// WCAG AA for text, so the initials stay legible whatever the hue.
    public static let minimumContrast = 4.5

    /// The color behind the initials for a palette slot: every hue keeps its tone, but the greens and cyans, which
    /// are bright at the same brightness, are darkened until white text on them reaches `minimumContrast`.
    public static func fill(at index: Int) -> Swatch {
        let slot = ((index % paletteSize) + paletteSize) % paletteSize
        let hue = Double(slot) / Double(paletteSize)
        var brightness = paletteBrightness
        while brightness > 0.2, contrastWithWhite(hue: hue, saturation: paletteSaturation, brightness: brightness) < minimumContrast {
            brightness -= 0.01
        }
        return Swatch(hue: hue, saturation: paletteSaturation, brightness: brightness)
    }

    /// WCAG contrast ratio of white against the given color.
    public static func contrastWithWhite(hue: Double, saturation: Double, brightness: Double) -> Double {
        let (r, g, b) = rgb(hue: hue, saturation: saturation, brightness: brightness)
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        return 1.05 / (luminance + 0.05)
    }

    private static func rgb(hue: Double, saturation: Double, brightness: Double) -> (Double, Double, Double) {
        let h = (hue - hue.rounded(.down)) * 6
        let sector = Int(h) % 6
        let f = h - Double(Int(h))
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * f)
        let t = brightness * (1 - saturation * (1 - f))
        switch sector {
        case 0: return (brightness, t, p)
        case 1: return (q, brightness, p)
        case 2: return (p, brightness, t)
        case 3: return (p, q, brightness)
        case 4: return (t, p, brightness)
        default: return (brightness, p, q)
        }
    }
}
