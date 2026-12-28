import CallKit
import MintzoCore
import MintzoXMPP
import UserNotifications
import os

/// Turns the generic alert the push server sends into one about the actual message. When a push arrives while the app
/// is not running it reads the newest messages of the account archive (with the keys it shares with the app), stores
/// what is new and rewrites the alert: who wrote it, what, under which conversation, and the number for the icon.
/// Whatever goes wrong, the alert is shown as the server worded it.
final class NotificationService: UNNotificationServiceExtension {
    /// The system gives an extension about 30 seconds. The archive run stops earlier, so there is time left to
    /// finish its work; the watchdog hands the alert over before the system takes the extension away.
    private static let catchUpTimeout: TimeInterval = 17
    private static let watchdogDelay: TimeInterval = 24
    /// A push that waited for the session in use still has to be over, with the session left, before the watchdog:
    /// what its run may take is counted from the push's arrival, and a run with less than this is not worth starting.
    private static let catchUpBudget: TimeInterval = 20
    private static let shortestCatchUp: TimeInterval = 5
    /// A push can come ahead of its message in the archive: when nothing is found the archive is asked again, about
    /// two and about five seconds after the first query.
    private static let archiveRetryDelays: [TimeInterval] = [2, 3]

    private let pending = PendingPush()

    /// Whether the extension may drop the server's alert (the notification filtering entitlement).
    fileprivate static let canSuppress = Bundle.main.object(forInfoDictionaryKey: "MintzoCanSuppress") as? Bool ?? false

    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let base = request.content.mutableCopy() as? UNMutableNotificationContent ?? UNMutableNotificationContent()
        pending.begin(base: base, handler: contentHandler)
        ExtensionLog.add("push received; \(os_proc_available_memory() / 1_048_576) MB available")

        let pending = pending
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.watchdogDelay) {
            if pending.completeWithFallback() { ExtensionLog.add("gave up: ran out of time") }
        }
        Task { @MainActor in
            let decision = await SessionHost.decide(for: pending)
            if case .show(_, let earlier, _) = decision, !pending.isFinished { await Self.post(earlier) }
            if pending.complete(decision) { ExtensionLog.add("alert delivered: \(decision.summary)") }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        if pending.completeWithFallback() { ExtensionLog.add("gave up: the system ended the extension") }
    }

    // MARK: Work

    /// Works out what to tell about this push. Only one push at a time does this for the process (see `SessionHost`).
    @MainActor
    fileprivate static func decide(session: SessionHost.Session, pending: PendingPush) async -> PushDecision {
        // The app needs to know whether it may count on this extension to drop the server's alert.
        SharedSettings.noteExtension(canSuppress: canSuppress)
        let undecided = PushPlanner.undecided(canSuppress: canSuppress)
        let store: MintzoCore.ChatStore
        do {
            store = MintzoCore.ChatStore(
                database: try MintzoDatabase.open(at: SharedContainer.databaseURL, role: .appExtension))
        } catch {
            ExtensionLog.add("database not usable: \(describe(error))")
            return undecided
        }
        guard let account = try? await store.accounts().first(where: \.isEnabled), let accountId = account.id else {
            ExtensionLog.add("no account is signed in")
            return undecided
        }
        guard let password = CredentialVault.password(for: account.jid) else {
            ExtensionLog.add("the password is not available (device locked since start?)")
            return undecided
        }

        let catchUp = PushCatchUp(
            accountId: accountId, jid: account.jid, password: password, store: store,
            lockURL: SharedContainer.omemoLockURL,
            streamStateURL: SharedContainer.isShared ? SharedContainer.streamStateURL : nil,
            streamLockURL: SharedContainer.isShared ? SharedContainer.streamLockURL : nil,
            appInfo: .forExtension, log: { ExtensionLog.add($0) })
        let appLedger = SharedSettings.alertLedger
        let runLedger = SharedSettings.pushRunLedger
        let badgeLedger = SharedSettings.badgeLedger
        // The app is the one holding the keys while it is alive, and it is not waited for: only when it has not been
        // seen a moment ago is the archive asked again for a message that may still be on its way there. What an
        // earlier push run stored does not stop the retry: the message of this push may be behind it.
        let retryDelays: [TimeInterval] = appLedger.hasRecent() ? [] : archiveRetryDelays

        func callPlan(_ call: PushCall) async -> NotificationPlan {
            let title = (try? await store.notificationTitle(accountId: accountId, jid: call.peer)) ?? call.peer
            return NotificationPlan(conversationJid: call.peer, title: title, body: .incomingCall(call.media))
        }

        /// What the user is told about what the run found.
        func conclude(_ outcome: PushCatchUp.Outcome?, fetched: Bool) async -> PushDecision {
            let notices = outcome?.notices ?? []
            if !notices.isEmpty { DatabaseChangeSignal.post() }
            // Asked after the run, as the app may have stored a message while it went on; and before this run is noted.
            let appHadIt = appLedger.hasRecent()
            let earlierRunHadIt = runLedger.hasRecent()
            // A push that follows right behind this one (a burst) finds what was stored here already, and must be able
            // to tell that it was dealt with.
            if let outcome, outcome.stats.stored > 0 || !notices.isEmpty { runLedger.record() }

            var plans = await NoticePlans.make(
                from: notices, store: store, accountId: accountId, showsPreview: SharedSettings.showsNotificationPreviews,
                kinds: SharedSettings.notificationKinds)
            // A call the phone is not going to ring for is announced, as the newest thing there is. Muting a chat does
            // not silence its calls: the other side is waiting.
            if let outcome, let call = outcome.call, !outcome.callHandled { plans.append(await callPlan(call)) }
            // Without the count, nothing is known about what the icon should show.
            let kinds = SharedSettings.notificationKinds
            guard let badge = try? await store.badgeCount(accountId: accountId, global: kinds) else { return undecided }
            let found = outcome?.explainsPush ?? false
            let handled = appHadIt || earlierRunHadIt
            let earlierGeneric = badgeLedger.genericAlerts
            let decision = PushPlanner.decide(
                news: plans, found: found, handledByApp: handled, fetched: fetched, canSuppress: canSuppress, badge: badge,
                earlierGeneric: earlierGeneric)
            // The alert that stays as the server worded it stands for a message nobody found; the icon keeps count.
            if PushPlanner.leavesGenericAlert(
                news: plans, found: found, handledByApp: handled, fetched: fetched, canSuppress: canSuppress)
            {
                badgeLedger.addGenericAlert()
            }
            ExtensionLog.add(
                "planned: \(plans.count) alert(s) of \(notices.count) new, found \(found), fetched \(fetched), "
                    + "app \(appHadIt), earlier run \(earlierRunHadIt), badge \(badge), generic before \(earlierGeneric)")
            return decision
        }

        // Where the run leaves the session open for the messages that follow, they are told one by one as they are
        // stored; the push itself is then dropped, as every alert it could have been is a notification of its own.
        let kept = KeptConnection()
        let linger: PushCatchUp.Linger? =
            canSuppress
            ? PushCatchUp.Linger(
                settled: { found in
                    let decision = await conclude(found, fetched: true)
                    kept.concluded = decision
                    switch decision {
                    case .generic:
                        return false
                    case .suppress:
                        break
                    case .show(let latest, let earlier, let badge):
                        await post(earlier + [latest], badge: badge, soundsLast: true)
                        kept.told += earlier.count + 1
                    }
                    kept.isKept = true
                    // From here on the server's alert is not wanted, whichever way this push ends.
                    pending.settle(on: .suppress(badge: 0))
                    session.isHolding = true
                    return true
                },
                until: { session.until },
                notice: { notice in
                    let previous = kept.alerts
                    kept.alerts = Task { @MainActor in
                        await previous?.value
                        DatabaseChangeSignal.post()
                        let plans = await NoticePlans.make(
                            from: [notice], store: store, accountId: accountId,
                            showsPreview: SharedSettings.showsNotificationPreviews, kinds: SharedSettings.notificationKinds)
                        guard !plans.isEmpty,
                            let badge = try? await store.badgeCount(
                                accountId: accountId, global: SharedSettings.notificationKinds)
                        else {
                            return
                        }
                        await post(plans, badge: badge + badgeLedger.genericAlerts, soundsLast: true)
                        kept.told += plans.count
                    }
                },
                ended: { session.isHolding = false })
            : nil

        var outcome: PushCatchUp.Outcome?
        var fetched = true
        let timeout = min(catchUpTimeout, catchUpBudget - Date().timeIntervalSince(session.window.began))
        guard timeout >= shortestCatchUp else {
            ExtensionLog.add("too late to read: the push waited for the session in use")
            return undecided
        }
        do {
            outcome = try await catchUp.run(timeout: timeout, retryDelays: retryDelays, linger: linger) { call in
                await ring(call, canSuppress: canSuppress, store: store, accountId: accountId)
            }
            ExtensionLog.add("caught up: \(outcome?.notices.count ?? 0) new message(s); \(outcome?.stats.description ?? "")")
        } catch {
            fetched = false
            ExtensionLog.add("catch-up failed: \(describe(error))")
        }

        guard kept.isKept else {
            // What the run found was worked out when it was done reading, unless it failed after that.
            if fetched, let concluded = kept.concluded { return concluded }
            return await conclude(outcome, fetched: fetched)
        }
        await kept.alerts?.value
        if let outcome, let call = outcome.call, !outcome.callHandled {
            await post([await callPlan(call)], badge: nil, soundsLast: true)
        }
        if let outcome, outcome.stats.stored > 0 { runLedger.record() }
        ExtensionLog.add("connection kept: \(kept.told) more alert(s) told by the extension")
        // Whatever the push was about is told already: the icon is right, and the alert of the server is dropped.
        let unread = (try? await store.badgeCount(accountId: accountId, global: SharedSettings.notificationKinds)) ?? 0
        return .suppress(badge: unread + badgeLedger.genericAlerts)
    }

    /// Hands a call to the system's call screen: it starts the app, which reports the call to CallKit and rings.
    /// Only possible with the notification filtering entitlement. Returns whether the phone will ring (or already
    /// has, for this call), so the alert is not needed.
    private static func ring(_ call: PushCall, canSuppress: Bool, store: MintzoCore.ChatStore, accountId: Int64) async -> Bool {
        guard canSuppress else {
            ExtensionLog.add("call found; not handed over (no filtering entitlement)")
            return false
        }
        let ledger = SharedSettings.callLedger
        // The app may have rung for it itself, or an earlier push may have.
        guard !ledger.contains(call.sid) else {
            ExtensionLog.add("call found; already dealt with")
            return true
        }
        var named = call
        named.name = try? await store.notificationTitle(accountId: accountId, jid: call.peer)
        do {
            try await CXProvider.reportNewIncomingVoIPPushPayload(named.payload)
            ledger.record(call.sid)
            ExtensionLog.add("call found; handed to the phone")
            return true
        } catch {
            ExtensionLog.add("call found; the system refused it: \(describe(error))")
            return false
        }
    }

    /// Tells the user through notifications of the extension's own. Without `badge`, the icon is left as it is. The
    /// last one has the sound when `soundsLast`: the alert of the server, which brings it, is not the one shown.
    @MainActor
    private static func post(_ plans: [NotificationPlan], badge: Int? = nil, soundsLast: Bool = false) async {
        let center = UNUserNotificationCenter.current()
        for (index, plan) in plans.enumerated() {
            let content = UNMutableNotificationContent()
            NoticePlans.apply(plan, to: content)
            if let badge { content.badge = NSNumber(value: badge) }
            if soundsLast, index == plans.count - 1 { content.sound = .default }
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    /// What goes into the log: the kind of failure, never a description that could carry message text.
    private static func describe(_ error: Error) -> String {
        switch error {
        case let failure as PushCatchUp.Failure: return failure.description
        case let failure as MintzoDatabase.OpenFailure: return "\(failure)"
        default: return String(describing: type(of: error))
        }
    }
}

/// The session this process keeps open between pushes. A push that comes while a run that took up the app's session
/// keeps it open finds the work done, or being done as the messages arrive: it is dropped, and what the connection
/// receives from then on is told by the run that holds it. Any other push waits for the run in progress, as it
/// would have waited for the lock, and reads for itself once it is over.
@MainActor
private enum SessionHost {
    @MainActor
    final class Session {
        var window: LingerWindow
        /// The run has found what the first push was about and keeps the connection open.
        var isHolding = false

        init(began: Date) { window = LingerWindow(began: began) }

        var until: Date { window.until }
        var canTakePush: Bool { isHolding && window.canTakePush() }
    }

    private static var current: Session?

    static func decide(for pending: PendingPush) async -> PushDecision {
        while let session = current {
            if session.canTakePush {
                session.window.notePush()
                pending.settle(on: .suppress(badge: 0))
                ExtensionLog.add("connection reused: this push is served by the session that is open")
                return .suppress(badge: 0)
            }
            guard !pending.isFinished else { return .generic(badge: nil) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // The watchdog may have ended this push while it waited: the databases are closed by then, and nothing here
        // would close them again.
        guard !pending.isFinished else { return .generic(badge: nil) }
        let session = Session(began: pending.arrivedAt)
        current = session
        defer { current = nil }
        return await NotificationService.decide(session: session, pending: pending)
    }
}

/// What a run that keeps its connection has told, shared with the closures the run calls.
@MainActor
private final class KeptConnection {
    /// What was concluded when the run was done reading.
    var concluded: PushDecision?
    /// The connection was kept, and the alerts are told by the extension itself.
    var isKept = false
    /// The alerts of the messages that arrived meanwhile, one after the other.
    var alerts: Task<Void, Never>?
    var told = 0
}

/// How many alerts this process is working on. iOS may run several instances of the extension in one process, and
/// `MintzoDatabase.suspendAll()` reaches every database of the process, so it must wait for the last one.
private enum ActiveRuns {
    private static let lock = NSLock()
    private static var count = 0

    static func started() {
        lock.withLock { count += 1 }
    }

    /// Suspends the databases when no other alert is being worked on. It is done while holding the lock so that an
    /// instance that starts at the same moment does not open a database that is suspended right after.
    static func finished() {
        lock.withLock {
            count -= 1
            if count <= 0 {
                count = 0
                // iOS ends a process that is suspended while it holds a lock on a database in the shared container.
                MintzoDatabase.suspendAll()
            }
        }
    }
}

/// The alert being worked on: it is handed to the system exactly once, by whichever finishes first (the work, the
/// watchdog or the system's own time limit).
private final class PendingPush: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((UNNotificationContent) -> Void)?
    private var base = UNMutableNotificationContent()
    private var fallback = PushPlanner.undecided(canSuppress: NotificationService.canSuppress)
    private(set) var arrivedAt = Date()

    var isFinished: Bool { lock.withLock { handler == nil } }

    func begin(base: UNMutableNotificationContent, handler: @escaping (UNNotificationContent) -> Void) {
        ActiveRuns.started()
        lock.withLock {
            self.base = base
            self.handler = handler
            arrivedAt = Date()
        }
    }

    /// What the watchdog and the system's time limit hand over when the work is not done in time: nothing is known
    /// about the push, so the alert is dropped where that is possible and left as the server worded it otherwise, until
    /// the user has been told through alerts of the extension's own.
    func settle(on decision: PushDecision) { lock.withLock { fallback = decision } }

    @discardableResult
    func completeWithFallback() -> Bool { complete(lock.withLock { fallback }) }

    /// Returns whether this call was the one that delivered the alert.
    @discardableResult
    func complete(_ decision: PushDecision) -> Bool {
        let taken: ((UNNotificationContent) -> Void, UNMutableNotificationContent)? = lock.withLock {
            guard let handler else { return nil }
            self.handler = nil
            return (handler, base)
        }
        guard let (handler, base) = taken else { return false }
        let content: UNNotificationContent
        switch decision {
        case .suppress:
            // Empty content drops the alert; only apps with the notification filtering entitlement may do that.
            content = UNNotificationContent()
        case .generic(let badge):
            if let badge { base.badge = NSNumber(value: badge) }
            content = base
        case .show(let latest, _, let badge):
            NoticePlans.apply(latest, to: base)
            base.badge = NSNumber(value: badge)
            content = base
        }
        // Only the last alert in flight suspends the databases (see `ActiveRuns`), right before the system may
        // suspend the process.
        ActiveRuns.finished()
        handler(content)
        return true
    }
}

private extension PushDecision {
    /// For the log: what was decided, with no text of the messages.
    var summary: String {
        switch self {
        case .show(_, let earlier, let badge): "rewritten (+\(earlier.count) earlier), badge \(badge)"
        case .suppress(let badge): "suppressed, badge \(badge)"
        case .generic(let badge): "generic, badge \(badge.map(String.init) ?? "unchanged")"
        }
    }
}
