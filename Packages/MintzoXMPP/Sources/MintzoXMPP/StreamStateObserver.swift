import Foundation
import Martin

/// Reads the stream management exchange of the app's own session (XEP-0198) without taking part in it, to tell the
/// notification extension how to resume that session while the app sleeps.
///
/// Martin keeps the resumption identifier and its counters to itself. What is read here is what goes over the wire, so
/// there are no counting rules to repeat: the identifier of the last `<enabled/>`, and the `h` of the last `<a/>` or
/// `<resume/>` the app sent. That `h` is never below what the server has taken as acknowledged and never above what
/// the server sent.
///
/// It must be registered before Martin's stream management module, which stops the stanzas it handles.
final class StreamStateObserver: XmppModuleBase, XmppModule, XmppStanzaFilter, Resetable {
    static let ID = "mintzo:stream-state"
    static let IDENTIFIER = XmppModuleIdentifier<StreamStateObserver>()

    struct Snapshot: Equatable {
        var id: String
        var h: UInt32
        var maxSeconds: Int?
    }

    private static let xmlns = "urn:xmpp:sm:3"

    let criteria = Criteria.empty()
    let features: [String] = []

    /// Called with the window the server grants a session that lost its connection, when it enables resumption.
    var onEnabled: (@Sendable (Int?) -> Void)?

    private let lock = NSLock()
    private var id: String?
    private var h: UInt32 = 0
    private var maxSeconds: Int?

    func process(stanza: Stanza) throws {}

    func processIncoming(stanza: Stanza) -> Bool {
        guard stanza.xmlns == Self.xmlns else { return false }
        switch stanza.name {
        case "enabled":
            let resume = stanza.getAttribute("resume")
            let window = stanza.getAttribute("max").flatMap { Int($0) }
            lock.withLock {
                id = (resume == "true" || resume == "1") ? stanza.getAttribute("id") : nil
                h = 0
                maxSeconds = window
            }
            onEnabled?(window)
        case "failed":
            lock.withLock { id = nil }
        default:
            break
        }
        return false
    }

    func processOutgoing(stanza: Stanza) {
        // A resumption states the count as well, and the server takes it as an acknowledgement.
        guard stanza.xmlns == Self.xmlns, stanza.name == "a" || stanza.name == "resume",
            let value = stanza.getAttribute("h").flatMap({ UInt32($0) })
        else { return }
        lock.withLock { h = value }
    }

    func reset(scopes: Set<ResetableScope>) {
        guard scopes.contains(.session) else { return }
        lock.withLock { id = nil }
    }

    /// What a resumption would need, or `nil` when the server did not enable resumption on the current session.
    func snapshot() -> Snapshot? {
        lock.withLock {
            guard let id else { return nil }
            return Snapshot(id: id, h: h, maxSeconds: maxSeconds)
        }
    }

    /// The `h` of the last acknowledgement the app sent, which stays after the session is reset.
    var lastAck: UInt32 { lock.withLock { h } }
}
