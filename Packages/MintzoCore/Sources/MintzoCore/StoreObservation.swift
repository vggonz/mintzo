import Foundation

/// Following a stream of stored values from the app, which suspends its databases when it goes to the background.
public enum StoreObservation {
    /// Passes every value of the sequence `makeSequence` returns to `body`. When the sequence ends because the database
    /// was suspended (see `MintzoDatabase.suspendAll()`), a new one is started after `retryDelay`, so the observer
    /// outlives the app going to the background. Returns when the sequence ends otherwise or the task is cancelled; any
    /// other error is thrown.
    public static func follow<Sequence: AsyncSequence>(
        isolation: isolated (any Actor)? = #isolation,
        retryDelay: Duration = .seconds(1),
        _ makeSequence: () -> Sequence,
        _ body: (Sequence.Element) async -> Void
    ) async throws where Sequence.Element: Sendable {
        while !Task.isCancelled {
            do {
                for try await value in makeSequence() { await body(value) }
                return
            } catch is CancellationError {
                return
            } catch where MintzoDatabase.isSuspension(error) {
                do { try await Task.sleep(for: retryDelay) } catch { return }
            }
        }
    }
}
