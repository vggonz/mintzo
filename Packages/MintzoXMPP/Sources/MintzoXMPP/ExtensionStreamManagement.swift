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

/// Stream management (XEP-0198) for the notification extension. It takes up the session the app left asleep on the
/// server, rather than signing in anew, to see what the server has held back for the phone: the push that woke the
/// extension is about one of those stanzas.
///
/// The extension never decrypts what the session replays. An OMEMO key is used up by its first decryption, and what
/// is decrypted has to be stored in the same step, which the archive allows with no gap and a live stanza does not.
/// So the replayed messages are only looked at for who they come from (`PushHints`) and the archive remains the source
/// of what they say.
///
/// Nor does it acknowledge more than the app did. The server keeps its queue, and the app receives all of it when it
/// resumes the session, as if the extension had never been there.
final class ExtensionStreamManagement: StreamManagementModule {
    enum Outcome: Equatable {
        /// The server has not answered the resumption yet, or it was not tried (the server offers no stream management).
        case pending
        case resumed
        /// The server does not hold the session any more: Martin signs in as usual, and the app's record is stale.
        case failed
    }

    private static let xmlns = "urn:xmpp:sm:3"
    private static let archiveNamespaces: Set<String> = ["urn:xmpp:mam:2", "urn:xmpp:mam:1"]

    let record: StreamResumptionRecord
    let binder = ResumedResourceBinder()

    private let lock = NSLock()
    private var isPlanned = true
    private var currentOutcome = Outcome.pending
    private var resumptionHandler: ((Result<Void, XMPPError>) -> Void)?
    private var replayWaiters: [@Sendable (Bool) -> Void] = []
    private var queuedHints = PushHints()

    init(record: StreamResumptionRecord) {
        self.record = record
        super.init()
    }

    var outcome: Outcome { lock.withLock { currentOutcome } }

    /// Who the stanzas the server replayed (and any that came after) are from.
    var hints: PushHints { lock.withLock { queuedHints } }

    override var resumptionEnabled: Bool { lock.withLock { isPlanned } }

    override func resume(completionHandler: @escaping (Result<Void, XMPPError>) -> Void) {
        lock.withLock { resumptionHandler = completionHandler }
        let element = Element(name: "resume", xmlns: Self.xmlns)
        element.setAttribute("h", value: String(record.h))
        element.setAttribute("previd", value: record.id)
        write(Stanza.from(element: element), writeCompleted: nil)
    }

    /// Whether the server has replayed everything it holds: it answers a request after the stanzas that precede it.
    func syncReplay(timeout: TimeInterval) async -> Bool {
        await awaitCallback(timeout, fallback: false) { [self] finish in
            lock.withLock { replayWaiters.append(finish) }
            write(Stanza.from(element: Element(name: "r", xmlns: Self.xmlns)), writeCompleted: nil)
        }
    }

    override func processIncoming(stanza: Stanza) -> Bool {
        if stanza.xmlns == Self.xmlns {
            switch stanza.name {
            case "resumed": didResume()
            case "failed": didFail(stanza)
            case "r": acknowledge()
            case "a": answered()
            default: break
            }
            return true
        }
        guard outcome == .resumed else { return false }
        switch stanza.name {
        case "presence":
            // Nothing here handles presence, and an unhandled stanza is answered with an error in the app's name.
            // The app sees it all when it takes the session back.
            return true
        case "iq":
            return stanza.type == .get || stanza.type == .set
        case "message":
            // Only a message that is not the answer to a query: whatever else is stored is stored from the archive.
            guard !Self.isArchiveResult(stanza) else { return false }
            let children = stanza.children.map { PushHints.Child(name: $0.name, xmlns: $0.xmlns) }
            lock.withLock {
                queuedHints.record(
                    type: stanza.getAttribute("type"), from: stanza.getAttribute("from"), children: children)
            }
            return true
        default:
            return false
        }
    }

    override func processOutgoing(stanza: Stanza) {}

    override func enable(
        resumption: Bool, maxResumptionTimeout: Int?, completionHandler: ((Result<String?, XMPPError>) -> Void)?
    ) {
        completionHandler?(.failure(.unexpected_request()))
    }

    override func request() {}

    override func sendAck() {}

    override func reset(scopes: Set<ResetableScope>) {
        super.reset(scopes: scopes)
        if scopes.contains(.session) { lock.withLock { isPlanned = false } }
    }

    private static func isArchiveResult(_ stanza: Stanza) -> Bool {
        stanza.children.contains { $0.name == "result" && archiveNamespaces.contains($0.xmlns ?? "") }
    }

    private func didResume() {
        let handler: ((Result<Void, XMPPError>) -> Void)? = lock.withLock {
            currentOutcome = .resumed
            defer { resumptionHandler = nil }
            return resumptionHandler
        }
        // Service discovery starts when Martin hears of the resumption, and needs the address.
        if let jid = record.boundJid { binder.resumed(as: Martin.JID(jid)) }
        handler?(.success(()))
    }

    private func didFail(_ stanza: Stanza) {
        let handler: ((Result<Void, XMPPError>) -> Void)? = lock.withLock {
            currentOutcome = .failed
            defer { resumptionHandler = nil }
            return resumptionHandler
        }
        handler?(.failure(stanza.error ?? .unexpected_request()))
    }

    /// The server asks how much has arrived: what the app acknowledged, and not a stanza more.
    private func acknowledge() {
        let element = Element(name: "a", xmlns: Self.xmlns)
        element.setAttribute("h", value: String(record.h))
        write(Stanza.from(element: element), writeCompleted: nil)
    }

    private func answered() {
        let waiters = lock.withLock { () -> [@Sendable (Bool) -> Void] in
            defer { replayWaiters = [] }
            return replayWaiters
        }
        for waiter in waiters { waiter(true) }
    }
}
