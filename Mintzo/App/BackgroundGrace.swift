import UIKit

/// Keeps the XMPP connection alive for a short time after the app leaves the foreground (so quick app
/// switches don't reconnect), then suspends it. Without push notifications iOS would kill the socket anyway.
@MainActor
final class BackgroundGrace {
    private let duration: Duration
    private var identifier = UIBackgroundTaskIdentifier.invalid
    private var work: Task<Void, Never>?
    private var suspend: (@MainActor () async -> Void)?
    private var onExpiry: (@MainActor () -> Void)?
    private var generation = 0

    init(duration: Duration = .seconds(20)) {
        self.duration = duration
    }

    /// `onExpiry` runs the moment iOS says the time is up, before `suspend`: the process may be suspended within seconds,
    /// and `suspend` has to wait for the connection to close.
    func begin(onExpiry: (@MainActor () -> Void)? = nil, suspend: @escaping @MainActor () async -> Void) {
        cancel()
        self.suspend = suspend
        self.onExpiry = onExpiry
        let token = generation
        identifier = UIApplication.shared.beginBackgroundTask(withName: "mintzo.grace") { [weak self] in
            MainActor.assumeIsolated { self?.expire() }
        }
        work = Task { [weak self, duration] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.generation == token else { return }
            await self.suspend?()
            guard self.generation == token else { return }
            self.finish()
        }
    }

    /// Called when the app returns to the foreground.
    func cancel() {
        generation += 1
        work?.cancel()
        work = nil
        suspend = nil
        onExpiry = nil
        finish()
    }

    /// iOS is about to suspend the process: drop the socket as fast as possible. The background task
    /// is released only after the suspend ran, and never if the app came back to the foreground meanwhile.
    private func expire() {
        work?.cancel()
        work = nil
        guard let suspend else {
            finish()
            return
        }
        onExpiry?()
        self.suspend = nil
        onExpiry = nil
        let token = generation
        Task { [weak self] in
            guard self?.generation == token else { return }
            await suspend()
            if self?.generation == token { self?.finish() }
        }
    }

    private func finish() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
