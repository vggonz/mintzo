import BackgroundTasks
import UIKit

/// Asks iOS to start the app in the background every so often, so it catches up with what push did not deliver: an
/// alert APNs dropped (the phone had no connection), a push the push service held back, or a catch-up that was too
/// long for the notification extension.
///
/// iOS decides when, and how often. It learns the user's habits, does nothing in Low Power Mode or when Background
/// App Refresh is off for Mintzo, and never starts an app the user force-quit from the app switcher.
@MainActor
enum BackgroundRefresh {
    static let identifier = "com.denibol.mintzo.refresh"
    /// The earliest the next run may start; the system picks the real moment.
    private static let interval: TimeInterval = 15 * 60
    /// How long the work gets to wind down once iOS says the time is up.
    private static let windDown: Duration = .seconds(2)

    /// Has to be called before the app finishes launching.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            MainActor.assumeIsolated { run(task) }
        }
    }

    static func schedule() {
        let scheduler = BGTaskScheduler.shared
        scheduler.cancel(taskRequestWithIdentifier: identifier)
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        do {
            try scheduler.submit(request)
        } catch let error as BGTaskScheduler.Error where error.code == .unavailable {
            // Background App Refresh is off (or this is a simulator): nothing to schedule, and nothing to report.
        } catch {
            ExtensionLog.add("refresh: could not be scheduled (\(type(of: error)))")
        }
    }

    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }

    private static func run(_ task: BGAppRefreshTask) {
        // The next run is lined up first, so a run that is cut short does not end the series.
        schedule()
        let completion = Completion(task)
        let work = Task { @MainActor in
            let succeeded = await AppLaunch.shared.catchUpInBackground()
            completion.finish(success: succeeded)
        }
        task.expirationHandler = {
            Task { @MainActor in
                guard !completion.isFinished else { return }
                // The process may be suspended any moment from here, and iOS kills one it suspends holding a lock on
                // a file in the shared container (0xDEAD10CC, seen on a refresh that was cut short at once). So the
                // database and the locks go first, and the work is left to wind down afterwards.
                AppLaunch.shared.releaseDatabaseInBackground("the refresh ran out of time")
                ExtensionLog.add("refresh: cut short by the system")
                // The catch-up answers to its own deadline rather than to cancellation; with the database let go of,
                // whatever it still does fails at once.
                work.cancel()
                try? await Task.sleep(for: windDown)
                // A cancelled run may still have taken a lock after the first release; none may outlive the task.
                AppLaunch.shared.releaseDatabaseInBackground("the refresh ran out of time")
                completion.finish(success: false)
            }
        }
    }
}

/// Tells iOS that a refresh is over, exactly once, however many paths get there.
@MainActor
private final class Completion {
    private let task: BGAppRefreshTask
    private(set) var isFinished = false

    init(_ task: BGAppRefreshTask) {
        self.task = task
    }

    func finish(success: Bool) {
        guard !isFinished else { return }
        isFinished = true
        task.setTaskCompleted(success: success)
    }
}
