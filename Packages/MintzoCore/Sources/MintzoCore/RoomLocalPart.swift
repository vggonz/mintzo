import Foundation

/// The part of a room's address before the `@`, as a person may choose it when creating a channel.
public enum RoomLocalPart: Equatable, Sendable {
    /// Nothing was typed: the app makes one up.
    case random
    /// A usable address, already lower case.
    case custom(String)
    case invalid

    public static let maxLength = 64

    /// Accepts ASCII letters, digits, `.`, `-` and `_`, starting and ending with a letter or a digit. That is a safe
    /// subset of what servers allow, and it never needs escaping in an `xmpp:` link. Addresses are not case
    /// sensitive, so capitals are lowered.
    public static func parse(_ text: String) -> RoomLocalPart {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .random }
        let lowered = trimmed.lowercased()
        let scalars = Array(lowered.unicodeScalars)
        guard scalars.count <= maxLength, let first = scalars.first, let last = scalars.last,
            isAlphanumeric(first), isAlphanumeric(last), scalars.allSatisfy({ isAlphanumeric($0) || "._-".unicodeScalars.contains($0) })
        else { return .invalid }
        return .custom(lowered)
    }

    private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
    }
}
