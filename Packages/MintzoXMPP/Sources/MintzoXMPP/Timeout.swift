import Foundation

/// The first of an operation's answer and a deadline wins; the other is ignored. For requests that cannot be
/// cancelled (Martin's IQ continuations), where a task group would wait for the slowest child.
func raceDeadline<T>(
    _ timeout: TimeInterval, fallback: T, operation: @escaping @Sendable () async -> T
) async -> T {
    await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
        let gate = OnceGate()
        let deadline = Task {
            guard (try? await Task.sleep(for: .seconds(timeout))) != nil else { return }
            if gate.claim() { continuation.resume(returning: fallback) }
        }
        Task {
            let value = await operation()
            deadline.cancel()
            if gate.claim() { continuation.resume(returning: value) }
        }
    }
}

/// The same for Martin's completion handlers: `start` receives the function that delivers the answer, which may be
/// called from any queue and any number of times; only the first call, or the deadline, counts.
func awaitCallback<T: Sendable>(
    _ timeout: TimeInterval, fallback: T, start: @escaping (@escaping @Sendable (T) -> Void) -> Void
) async -> T {
    await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
        let gate = OnceGate()
        let finish: @Sendable (T) -> Void = { value in
            if gate.claim() { continuation.resume(returning: value) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(fallback) }
        start(finish)
    }
}
