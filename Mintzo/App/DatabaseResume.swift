import MintzoCore
import UIKit

/// The database is let go of while the app is in the background and picked up again when the window becomes active.
/// Something the user does in between (a tap on a notification arrives before the window is active) reaches it too early.
@MainActor
enum DatabaseResume {
    /// Whether the app is on screen or about to be.
    static var isForeground: Bool { UIApplication.shared.applicationState != .background }

    /// Runs a database call the user asked for. If the database is still suspended, it is resumed and the call tried
    /// again a few times; a call made while the app is in the background is left alone, as holding the database there
    /// is what the suspension prevents.
    static func retrying<Value>(_ work: () async throws -> Value) async throws -> Value {
        var retries = 0
        while true {
            do {
                return try await work()
            } catch where MintzoDatabase.isSuspension(error) && retries < 10 && isForeground {
                retries += 1
                MintzoDatabase.resumeAll()
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}
