import Foundation

/// How long the notification extension keeps its connection open once it has found what the first push was about, so
/// that the pushes that follow find the work done. Every push moves the end of the window, up to a cap counted from
/// the first one: the system gives an extension about half a minute for a push, and the run needs a few seconds to
/// leave the session.
public struct LingerWindow: Sendable, Equatable {
    /// How long the connection is kept after the latest push.
    public static let afterPush: TimeInterval = 10
    /// The most it is kept, from the first push.
    public static let cap: TimeInterval = 18
    /// A push that comes with less time left than this would not be served by the connection: it would be gone before
    /// what the push is about could arrive.
    public static let joinMargin: TimeInterval = 3

    public let began: Date
    public private(set) var lastPush: Date

    public init(began: Date) {
        self.began = began
        lastPush = began
    }

    public var until: Date {
        min(lastPush.addingTimeInterval(Self.afterPush), began.addingTimeInterval(Self.cap))
    }

    public func canTakePush(at now: Date = Date()) -> Bool {
        until.timeIntervalSince(now) > Self.joinMargin
    }

    /// A push that the connection serves. The end of the window never moves back.
    public mutating func notePush(at date: Date = Date()) {
        lastPush = max(lastPush, date)
    }
}
