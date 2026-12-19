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

    private let pending = PendingPush()

    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let base = request.content.mutableCopy() as? UNMutableNotificationContent ?? UNMutableNotificationContent()
        pending.begin(base: base, handler: contentHandler)
        ExtensionLog.add("push received; \(os_proc_available_memory() / 1_048_576) MB available")

        let pending = pending
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.watchdogDelay) {
            if pending.complete(.generic(badge: nil)) { ExtensionLog.add("gave up: ran out of time") }
        }
        Task { @MainActor in
            let decision = await Self.decide()
            if case .show(_, let earlier, _) = decision, !pending.isFinished { await Self.post(earlier) }
            if pending.complete(decision) { ExtensionLog.add("alert delivered: \(decision.summary)") }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        if pending.complete(.generic(badge: nil)) { ExtensionLog.add("gave up: the system ended the extension") }
    }

    // MARK: Work

    @MainActor
    private static func decide() async -> PushDecision {
        let canSuppress = Bundle.main.object(forInfoDictionaryKey: "MintzoCanSuppress") as? Bool ?? false
        let store: MintzoCore.ChatStore
        do {
            store = MintzoCore.ChatStore(
                database: try MintzoDatabase.open(at: SharedContainer.databaseURL, role: .appExtension))
        } catch {
            ExtensionLog.add("database not usable: \(describe(error))")
            return .generic(badge: nil)
        }
        guard let account = try? await store.accounts().first(where: \.isEnabled), let accountId = account.id else {
            ExtensionLog.add("no account is signed in")
            return .generic(badge: nil)
        }
        guard let password = CredentialVault.password(for: account.jid) else {
            ExtensionLog.add("the password is not available (device locked since start?)")
            return .generic(badge: nil)
        }

        let catchUp = PushCatchUp(
            accountId: accountId, jid: account.jid, password: password, store: store,
            lockURL: SharedContainer.omemoLockURL, appInfo: appInfo, log: { ExtensionLog.add($0) })
        var outcome: PushCatchUp.Outcome?
        var fetched = true
        do {
            outcome = try await catchUp.run(timeout: catchUpTimeout) { call in
                await ring(call, canSuppress: canSuppress, store: store, accountId: accountId)
            }
            ExtensionLog.add("caught up: \(outcome?.notices.count ?? 0) new message(s)")
        } catch {
            fetched = false
            ExtensionLog.add("catch-up failed: \(describe(error))")
        }
        let notices = outcome?.notices ?? []
        if !notices.isEmpty { DatabaseChangeSignal.post() }

        let showsPreview = SharedSettings.showsNotificationPreviews
        var titles: [String: String] = [:]
        var plans: [NotificationPlan] = []
        for notice in notices {
            let jid = notice.conversationJid
            if (try? await store.isConversationMuted(accountId: accountId, jid: jid)) == true { continue }
            if titles[jid] == nil {
                titles[jid] = (try? await store.notificationTitle(accountId: accountId, jid: jid)) ?? jid
            }
            plans.append(
                NotificationPlan(
                    conversationJid: jid, title: titles[jid] ?? jid, senderNick: notice.senderNick,
                    body: NotificationBody(
                        text: notice.body, isUnreadable: notice.isUnreadable, attachmentKind: notice.attachmentKind,
                        showsPreview: showsPreview)))
        }
        // A call the phone is not going to ring for is announced, as the newest thing there is. Muting a chat does not
        // silence its calls: the other side is waiting.
        if let outcome, let call = outcome.call, !outcome.callHandled {
            let title = (try? await store.notificationTitle(accountId: accountId, jid: call.peer)) ?? call.peer
            plans.append(NotificationPlan(conversationJid: call.peer, title: title, body: .incomingCall(call.media)))
        }
        // Without the count, the icon keeps what it shows rather than a wrong number.
        guard let badge = try? await store.unreadBadgeCount(accountId: accountId) else { return .generic(badge: nil) }
        return PushPlanner.decide(news: plans, fetched: fetched, canSuppress: canSuppress, badge: badge)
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

    /// The alerts for the messages before the newest one; the push itself is rewritten to show that one.
    @MainActor
    private static func post(_ plans: [NotificationPlan]) async {
        let center = UNUserNotificationCenter.current()
        for plan in plans {
            let content = UNMutableNotificationContent()
            apply(plan, to: content)
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    fileprivate static func apply(_ plan: NotificationPlan, to content: UNMutableNotificationContent) {
        content.title = plan.title
        content.body = PreviewText.notificationText(for: plan.body, senderNick: plan.senderNick)
        content.threadIdentifier = plan.threadIdentifier
        content.categoryIdentifier = NotificationKeys.category
        // Completes the stack's "N more messages from …" line (see the category the app registers).
        content.summaryArgument = plan.title
        var info = content.userInfo
        info[NotificationKeys.jid] = plan.conversationJid
        content.userInfo = info
    }

    private static var appInfo: XMPPAccountSession.AppInfo {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return XMPPAccountSession.AppInfo(
            name: "Mintzo",
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            os: "iOS \(version.majorVersion).\(version.minorVersion)")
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

    var isFinished: Bool { lock.withLock { handler == nil } }

    func begin(base: UNMutableNotificationContent, handler: @escaping (UNNotificationContent) -> Void) {
        ActiveRuns.started()
        lock.withLock {
            self.base = base
            self.handler = handler
        }
    }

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
            NotificationService.apply(latest, to: base)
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
