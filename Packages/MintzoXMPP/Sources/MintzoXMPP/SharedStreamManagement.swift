import Foundation
import Martin
import MintzoCore

/// The resource binder of a stream that is resumed instead of bound: the session already has its address, the one the
/// app was given, and Martin's service discovery waits for it.
final class ResumedResourceBinder: ResourceBinderModule {
    private let lock = NSLock()
    private var resumedJid: Martin.JID?

    func resumed(as jid: Martin.JID) {
        lock.withLock { resumedJid = jid }
    }

    override var bindedJid: Martin.JID? {
        super.bindedJid ?? lock.withLock { resumedJid }
    }
}

/// Stream management (XEP-0198) for the one session that the app and the notification extension take turns on: whoever
/// lets the connection go leaves the session on the server, and the other resumes it.
///
/// Martin's own module keeps its counters to itself, so the two processes could not hand them over. This one keeps the
/// count of received stanzas in a `HandledTracker` and says what it holds (`snapshot`, `adopt`).
///
/// The app acknowledges what it receives, as Martin does. The extension acknowledges only what it has handled: a
/// stanza the server is told about is forgotten by the server, so it must be stored first, or it is lost with the
/// process. The extension also takes in what it can understand of a resumed session live (messages, handed to
/// `onLiveMessage`) and leaves the rest to the app (`markStale`).
final class SharedStreamManagement: StreamManagementModule {
    enum Role {
        case app
        case notificationExtension
    }

    enum Outcome: Equatable {
        /// The server has not answered a resumption yet, or none was tried.
        case pending
        case resumed
        /// The server does not hold the session any more.
        case failed
    }

    /// What a resumption needs.
    struct Held: Equatable {
        var id: String
        var h: UInt32
        var maxSeconds: Int?
    }

    private static let xmlns = "urn:xmpp:sm:3"
    private static let archiveNamespaces: Set<String> = ["urn:xmpp:mam:2", "urn:xmpp:mam:1"]
    private static let pubsubEventNamespace = "http://jabber.org/protocol/pubsub#event"
    /// The device lists and keys of OMEMO: the extension keeps them up to date by itself.
    private static let omemoNodePrefix = "eu.siacs.conversations.axolotl"

    let role: Role
    /// Resource binding, for a stream that is resumed instead of bound; it has to be registered in place of Martin's.
    let binder = ResumedResourceBinder()

    /// Called with the window the server grants a session that lost its connection, when it enables resumption.
    var onEnabled: (@Sendable (Int?) -> Void)?
    /// Called before an acknowledgement goes out, with the count it states and whether the app has to sign in anew
    /// rather than resume. Whoever persists the session writes it here: the server forgets what it is told arrived,
    /// so a record that is behind the acknowledgement is a record that cannot be resumed.
    var onAcknowledge: (@Sendable (_ h: UInt32, _ staleForApp: Bool) -> Void)?
    /// The extension's only: called on Martin's queue with each message of a resumed session that is neither an archive
    /// result nor a notification from a pubsub node. The receiver calls `complete` with the number when the effects of
    /// the message are stored, which may be later, from any queue; a message it never completes is replayed to the app.
    var onLiveMessage: (@Sendable (Stanza, UInt32) -> Void)?

    private let lock = NSLock()
    /// Acknowledgements are computed and written here, one at a time, so that none overtakes an earlier one: a server
    /// ends the session of a client whose count goes backwards.
    private let ackQueue = DispatchQueue(label: "com.denibol.mintzo.stream-ack")

    private var heldId: String?
    private var window: Int?
    private var boundJid: String?
    private var acking = false
    private var counted = HandledTracker()
    private var sentCount: UInt32 = 0
    private var unconfirmed: [Stanza] = []
    private var lastAckSent: UInt32 = 0
    private var ackPending = false
    private var lastRequestAt = Date.distantPast
    private var currentOutcome = Outcome.pending
    private var staleForApp = false
    private var stopped = false
    private var enabling: ((Result<String?, XMPPError>) -> Void)?
    private var resuming: ((Result<Void, XMPPError>) -> Void)?
    private var replayWaiters: [@Sendable (Bool) -> Void] = []
    private var flushWaiters: [@Sendable (Bool) -> Void] = []

    init(role: Role) {
        self.role = role
        super.init()
    }

    // MARK: State

    var outcome: Outcome { lock.withLock { currentOutcome } }

    /// How many stanzas, from the start of the session, were handled.
    var handledCount: UInt32 { lock.withLock { counted.handled } }

    /// How many stanzas were received and are not handled yet.
    var outstanding: UInt32 { lock.withLock { counted.outstanding } }

    /// Whether the app has to sign in anew, because what the extension took in cannot be told to it again.
    var isStale: Bool { lock.withLock { staleForApp } }

    /// The session as a resumption needs it, or `nil` when the server did not enable resumption on it.
    func snapshot() -> Held? {
        lock.withLock { heldId.map { Held(id: $0, h: counted.handled, maxSeconds: window) } }
    }

    /// Takes over the session another process left on the server: it is resumed the next time the stream starts.
    func adopt(_ record: StreamResumptionRecord) {
        lock.withLock {
            heldId = record.id
            window = record.maxSeconds
            boundJid = record.boundJid
            acking = false
            counted.reset(to: record.h)
            lastAckSent = record.h
            sentCount = 0
            unconfirmed = []
            currentOutcome = .pending
            staleForApp = record.staleForApp
            stopped = false
        }
    }

    /// Lets go of the session, so that the next stream is bound anew.
    func forgetSession() { reset() }

    /// Marks a stanza as handled; the server is told so shortly after.
    func complete(_ number: UInt32) {
        lock.withLock { counted.complete(number) }
        scheduleAcknowledgement()
    }

    /// Notes that something was acknowledged which only the app's memory would have kept (a contact's presence, a
    /// roster change), so that the app signs in anew and learns it again.
    func markStale() {
        lock.withLock { staleForApp = true }
    }

    // MARK: Module

    override var ackEnabled: Bool { lock.withLock { acking } }

    override var resumptionEnabled: Bool { lock.withLock { heldId != nil } }

    override var resumptionTime: TimeInterval? { lock.withLock { window.map { TimeInterval($0) } } }

    override func enable(
        resumption: Bool, maxResumptionTimeout: Int?, completionHandler: ((Result<String?, XMPPError>) -> Void)?
    ) {
        // The extension never starts a session of its own: whatever it signs in anew would be one more session to hold.
        guard role == .app, !(ackEnabled || resumptionEnabled) else {
            completionHandler?(.failure(.unexpected_request()))
            return
        }
        lock.withLock { enabling = completionHandler }
        let element = Element(name: "enable", xmlns: Self.xmlns)
        if resumption {
            element.setAttribute("resume", value: "true")
            if let seconds = maxResumptionTimeout ?? self.maxResumptionTimeout {
                element.setAttribute("max", value: String(seconds))
            }
        }
        write(Stanza.from(element: element), writeCompleted: nil)
    }

    override func resume(completionHandler: @escaping (Result<Void, XMPPError>) -> Void) {
        // The `h` of a resumption is an acknowledgement as well, so it is recorded like the others and in their order.
        let (id, h) = ackQueue.sync { () -> (String?, UInt32) in
            let state = lock.withLock { () -> (id: String?, h: UInt32, stale: Bool) in
                resuming = completionHandler
                // What was received and not handled comes again, so the count starts anew from what was.
                let h = counted.handled
                counted.reset(to: h)
                lastAckSent = h
                return (heldId, h, staleForApp)
            }
            onAcknowledge?(state.h, state.stale)
            return (state.id, state.h)
        }
        let element = Element(name: "resume", xmlns: Self.xmlns)
        element.setAttribute("h", value: String(h))
        element.setAttribute("previd", value: id)
        write(Stanza.from(element: element), writeCompleted: nil)
    }

    override func reset(scopes: Set<ResetableScope>) {
        lock.withLock { ackPending = false }
        if scopes.contains(.stream) {
            lock.withLock { acking = false }
            finishWaiting(false)
        }
        if scopes.contains(.session) { reset() }
    }

    override func reset() {
        lock.withLock {
            heldId = nil
            window = nil
            boundJid = nil
            acking = false
            counted.reset()
            sentCount = 0
            unconfirmed = []
            lastAckSent = 0
            enabling = nil
            resuming = nil
        }
        finishWaiting(false)
    }

    override func processIncoming(stanza: Stanza) -> Bool {
        if stanza.xmlns == Self.xmlns {
            switch stanza.name {
            case "enabled": didEnable(stanza)
            case "resumed": didResume(stanza)
            case "failed": didFail(stanza)
            case "r": ackQueue.async { [self] in emitAcknowledgement(force: true) }
            case "a": didAnswer(stanza)
            default: break
            }
            return true
        }
        guard isStanza(stanza), ackEnabled else { return false }
        switch role {
        case .app:
            lock.withLock {
                let number = counted.receive()
                counted.complete(number)
            }
            scheduleAcknowledgement()
            return false
        case .notificationExtension:
            return routeForExtension(stanza)
        }
    }

    override func processOutgoing(stanza: Stanza) {
        guard isStanza(stanza) else { return }
        let asks = lock.withLock { () -> Bool in
            guard acking else { return false }
            sentCount = sentCount &+ 1
            unconfirmed.append(stanza)
            return unconfirmed.count > 3
        }
        if asks { request() }
    }

    /// Asks the server how much it has received of what was sent.
    override func request() {
        let due = lock.withLock { () -> Bool in
            guard acking, Date().timeIntervalSince(lastRequestAt) >= 1 else { return false }
            lastRequestAt = Date()
            return true
        }
        guard due else { return }
        write(Stanza.from(element: Element(name: "r", xmlns: Self.xmlns)), writeCompleted: nil)
    }

    /// Tells the server how much was received, when that is more than it was last told.
    override func sendAck() {
        ackQueue.sync { emitAcknowledgement(force: false) }
    }

    // MARK: Waiting for the server

    /// Whether the server has acknowledged everything sent: it is asked, and waited for up to `timeout`. A resumption
    /// by another process cannot send again what a session left unacknowledged, so whoever lets go of the session
    /// first makes sure there is nothing.
    ///
    /// Only a message must not be given up. A request that was never answered (a ping that found the connection dead, a
    /// service discovery, a room join) or a presence leaves nothing for the next process to send, and the failed check
    /// that dropped the connection would otherwise keep the extension away from the session every time.
    func flush(timeout: TimeInterval) async -> Bool {
        let (isPending, isLive) = lock.withLock { (!unconfirmed.isEmpty, acking) }
        guard isPending else { return true }
        // A stream that dropped, or is being resumed, keeps what it sent for resending, and nobody can confirm it now.
        guard isLive else { return !holdsUnconfirmedMessage }
        let confirmed = await awaitCallback(timeout, fallback: false) { [self] finish in
            lock.withLock { flushWaiters.append(finish) }
            write(Stanza.from(element: Element(name: "r", xmlns: Self.xmlns)), writeCompleted: nil)
        }
        return confirmed || !holdsUnconfirmedMessage
    }

    private var holdsUnconfirmedMessage: Bool {
        lock.withLock { unconfirmed.contains { $0.name == "message" } }
    }

    /// The extension lets go of the session: what was handled is acknowledged, the server is asked to confirm what was
    /// sent, and nothing goes out afterwards. What it returns is what the record states for the app, which resumes with
    /// that count: it is never behind an acknowledgement the server got, and never ahead of what the server sent.
    func conclude(timeout: TimeInterval) async -> (h: UInt32, stale: Bool) {
        sendAck()
        _ = await flush(timeout: timeout)
        return ackQueue.sync { lock.withLock { stopped = true; return (counted.handled, staleForApp) } }
    }

    /// Whether the server has replayed everything it holds: it answers a request after the stanzas that precede it.
    func syncReplay(timeout: TimeInterval) async -> Bool {
        await awaitCallback(timeout, fallback: false) { [self] finish in
            lock.withLock { replayWaiters.append(finish) }
            write(Stanza.from(element: Element(name: "r", xmlns: Self.xmlns)), writeCompleted: nil)
        }
    }

    private func finishWaiting(_ result: Bool) {
        let waiters = lock.withLock { () -> [@Sendable (Bool) -> Void] in
            defer {
                replayWaiters = []
                flushWaiters = []
            }
            return replayWaiters + flushWaiters
        }
        for waiter in waiters { waiter(result) }
    }

    // MARK: What the server sends

    private func didEnable(_ stanza: Stanza) {
        let resume = stanza.getAttribute("resume")
        let canResume = resume == "true" || resume == "1"
        let id = stanza.getAttribute("id")
        let seconds = stanza.getAttribute("max").flatMap { Int($0) }
        let handler: ((Result<String?, XMPPError>) -> Void)? = lock.withLock {
            heldId = canResume ? id : nil
            window = seconds
            acking = true
            counted.reset()
            sentCount = 0
            unconfirmed = []
            lastAckSent = 0
            defer { enabling = nil }
            return enabling
        }
        onEnabled?(seconds)
        handler?(.success(id))
    }

    private func didResume(_ stanza: Stanza) {
        let confirmed = stanza.getAttribute("h").flatMap { UInt32($0) } ?? 0
        let (handler, resend, jid) = lock.withLock { () -> (((Result<Void, XMPPError>) -> Void)?, [Stanza], String?) in
            trim(toConfirmed: confirmed)
            sentCount = confirmed
            acking = true
            currentOutcome = .resumed
            let pending = unconfirmed
            unconfirmed = []
            defer { resuming = nil }
            return (resuming, pending, boundJid)
        }
        // Service discovery starts when Martin hears of the resumption, and needs the address.
        if let jid { binder.resumed(as: Martin.JID(jid)) }
        // Each goes through `processOutgoing` again, which counts it and keeps it until it is acknowledged.
        for stanza in resend { write(stanza, writeCompleted: nil) }
        handler?(.success(()))
    }

    private func didFail(_ stanza: Stanza) {
        let (resumption, enablement) = lock.withLock { (resuming, enabling) }
        reset()
        if resumption != nil { lock.withLock { currentOutcome = .failed } }
        let error = stanza.error ?? .unexpected_request()
        resumption?(.failure(error))
        enablement?(.failure(error))
    }

    private func didAnswer(_ stanza: Stanza) {
        let confirmed = stanza.getAttribute("h").flatMap { UInt32($0) } ?? 0
        let waiters = lock.withLock { () -> [@Sendable (Bool) -> Void] in
            trim(toConfirmed: confirmed)
            var ready = replayWaiters
            replayWaiters = []
            if unconfirmed.isEmpty {
                ready += flushWaiters
                flushWaiters = []
            }
            return ready
        }
        for waiter in waiters { waiter(true) }
    }

    /// Forgets the stanzas the server says it has received. Call with the lock held.
    private func trim(toConfirmed confirmed: UInt32) {
        if Int(confirmed) > Int(sentCount) { sentCount = confirmed }
        let pending = max(Int(sentCount) - Int(confirmed), 0)
        if unconfirmed.count > pending { unconfirmed.removeFirst(unconfirmed.count - pending) }
    }

    // MARK: Acknowledging

    private func scheduleAcknowledgement() {
        let schedules = lock.withLock { () -> Bool in
            guard !ackPending else { return false }
            ackPending = true
            return true
        }
        guard schedules else { return }
        ackQueue.asyncAfter(deadline: .now() + ackDelay) { [self] in
            lock.withLock { ackPending = false }
            emitAcknowledgement(force: false)
        }
    }

    /// Runs on `ackQueue`.
    private func emitAcknowledgement(force: Bool) {
        let state = lock.withLock { () -> (h: UInt32, stale: Bool)? in
            guard acking, !stopped else { return nil }
            let h = counted.handled
            guard force || h != lastAckSent else { return nil }
            lastAckSent = h
            return (h, staleForApp)
        }
        guard let state else { return }
        onAcknowledge?(state.h, state.stale)
        let element = Element(name: "a", xmlns: Self.xmlns)
        element.setAttribute("h", value: String(state.h))
        write(Stanza.from(element: element), writeCompleted: nil)
    }

    // MARK: The extension's view of a resumed session

    /// Counts a stanza of a session the extension resumed, and says whether it is stopped here (`true`) or goes on to
    /// the modules. What only the app could make use of is acknowledged all the same, and the app told to sign in anew.
    private func routeForExtension(_ stanza: Stanza) -> Bool {
        guard outcome == .resumed else { return false }
        let number = lock.withLock { counted.receive() }
        switch stanza.name {
        case "presence":
            // Nothing here handles presence, and an unhandled stanza is answered with an error in the app's name.
            markStale()
            complete(number)
            return true
        case "iq":
            guard stanza.type == .get || stanza.type == .set else {
                // The answer to a request of the extension's own.
                complete(number)
                return false
            }
            markStale()
            complete(number)
            return true
        case "message":
            if Self.isArchiveResult(stanza) {
                complete(number)
                return false
            }
            if let node = Self.pubsubNode(of: stanza) {
                if !node.hasPrefix(Self.omemoNodePrefix) { markStale() }
                complete(number)
                return false
            }
            guard let onLiveMessage else {
                complete(number)
                return true
            }
            onLiveMessage(stanza, number)
            return true
        default:
            complete(number)
            return false
        }
    }

    private static func isArchiveResult(_ stanza: Stanza) -> Bool {
        stanza.children.contains { $0.name == "result" && archiveNamespaces.contains($0.xmlns ?? "") }
    }

    /// The node a pubsub notification (XEP-0060) comes from, or `nil` when the message is not one.
    private static func pubsubNode(of stanza: Stanza) -> String? {
        guard let event = stanza.children.first(where: { $0.name == "event" && $0.xmlns == pubsubEventNamespace })
        else { return nil }
        return event.children.first?.getAttribute("node") ?? ""
    }
}
