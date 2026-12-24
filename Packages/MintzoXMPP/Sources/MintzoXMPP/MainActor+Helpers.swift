import Foundation

/// Runs on the main actor from callbacks already delivered on the main queue.
func onMain(_ work: @MainActor () -> Void) {
    MainActor.assumeIsolated(work)
}
