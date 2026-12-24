import Foundation

/// Counts the stretches of long messages that are on screen and writes when they appear to Settings → Diagnostics, to
/// show whether the chat builds them while it is being placed. Numbers only, and a small number of lines for each
/// chat that is opened.
enum LongMessageProbe {
    private static let lock = NSLock()
    private static let limit = 30
    nonisolated(unsafe) private static var origin = ProcessInfo.processInfo.systemUptime
    nonisolated(unsafe) private static var onScreen = 0
    nonisolated(unsafe) private static var logged = 0

    /// Starts the clock and the count for a chat that has just been opened.
    static func begin() {
        lock.withLock {
            origin = ProcessInfo.processInfo.systemUptime
            onScreen = 0
            logged = 0
        }
    }

    /// Milliseconds since the chat was opened.
    static var elapsed: Int { lock.withLock { milliseconds() } }

    /// How many stretches are on screen now.
    static var stretchesOnScreen: Int { lock.withLock { onScreen } }

    static func note(index: Int, of count: Int, appeared: Bool) {
        let line: String? = lock.withLock {
            onScreen = max(onScreen + (appeared ? 1 : -1), 0)
            guard logged < limit else { return nil }
            logged += 1
            return "chat: stretch \(index + 1)/\(count) \(appeared ? "appeared" : "left") ms=\(milliseconds()) "
                + "onScreen=\(onScreen)"
        }
        if let line { ExtensionLog.add(line) }
    }

    private static func milliseconds() -> Int {
        Int((ProcessInfo.processInfo.systemUptime - origin) * 1_000)
    }
}
