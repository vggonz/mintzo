import Foundation

/// How long a chat stays silent. Muting is stored as the moment it ends (`Conversation.mutedUntil`), so it expires
/// by itself; a mute without end is stored as `Date.distantFuture`.
public enum MuteDuration: String, CaseIterable, Sendable {
    case eightHours
    case oneWeek
    case forever

    /// An end this far away is read as "forever", whatever the clock does after a round trip through the database.
    static let foreverThreshold: TimeInterval = 50 * 365 * 24 * 3600

    public func end(from now: Date = Date()) -> Date {
        switch self {
        case .eightHours: now.addingTimeInterval(8 * 3600)
        case .oneWeek: now.addingTimeInterval(7 * 24 * 3600)
        case .forever: Date.distantFuture
        }
    }
}

extension Conversation {
    public func isMutedForever(at date: Date = Date()) -> Bool {
        guard let mutedUntil else { return false }
        return mutedUntil > date.addingTimeInterval(MuteDuration.foreverThreshold)
    }
}
