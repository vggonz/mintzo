import Foundation

/// Keeps count of the stanzas a stream management session (XEP-0198) has received, and of how many of them, counted from
/// the first, have been handled: the number a client may acknowledge.
///
/// Acknowledging a stanza tells the server to forget it. A stanza that is acknowledged before it is stored would be lost
/// if the process dies in between, so a client that stores asynchronously acknowledges only what is stored. Stanzas finish
/// in any order, but the server can only be told "everything up to here", so the acknowledged count stops at the first
/// stanza that is still being handled.
///
/// Stanzas are numbered from 1 and the numbers wrap around at 2^32, as the counts of the protocol do.
public struct HandledTracker: Sendable, Equatable {
    /// How many stanzas have been received (the number of the last one).
    public private(set) var received: UInt32
    /// How many stanzas, from the first, have been handled.
    public private(set) var handled: UInt32
    /// Numbers beyond the handled ones that were handled already.
    private var finishedAhead: Set<UInt32> = []

    /// Starts counting after `handled` stanzas, as a resumed session does with the count the server holds.
    public init(handled: UInt32 = 0) {
        self.received = handled
        self.handled = handled
    }

    /// How many received stanzas are not yet covered by `handled`.
    public var outstanding: UInt32 { received &- handled }

    /// Counts a stanza and returns its number.
    @discardableResult
    public mutating func receive() -> UInt32 {
        received = received &+ 1
        return received
    }

    /// Marks a stanza as handled. A number that was not issued, or is covered already, changes nothing.
    public mutating func complete(_ number: UInt32) {
        let distance = number &- handled
        guard distance >= 1, distance <= outstanding else { return }
        guard number == handled &+ 1 else {
            finishedAhead.insert(number)
            return
        }
        handled = number
        while finishedAhead.remove(handled &+ 1) != nil { handled = handled &+ 1 }
    }

    /// Starts again from a count the server confirmed (a session that was resumed or enabled).
    public mutating func reset(to count: UInt32 = 0) {
        self = HandledTracker(handled: count)
    }
}
