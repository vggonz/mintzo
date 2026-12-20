import Foundation
import Martin
import MintzoCore

/// Looks at call signaling before Martin's Jingle module handles it, to read what Martin does not pass on:
/// the `<delay/>` of a proposal and the `<reason/>` of a termination. It must be registered before `JingleModule`.
final class CallSignalGate: XmppModuleBase, XmppModule {
    static let ID = "mintzo:call-gate"
    static let IDENTIFIER = XmppModuleIdentifier<CallSignalGate>()

    /// A proposal older than this is not worth ringing for.
    static let staleAfter: TimeInterval = PushCall.maxAge

    let criteria = Criteria.or(
        Criteria.name("iq").add(Criteria.name("jingle", xmlns: JingleModule.XMLNS)),
        Criteria.name("message").add(Criteria.xmlns(JingleModule.MESSAGE_INITIATION_XMLNS)))
    let features: [String] = []

    private let lock = NSLock()
    private var proposalDates: [String: Date] = [:]
    private var reasons: [String: String] = [:]
    private var reasonTexts: [String: String] = [:]

    func process(stanza: Stanza) throws {
        if let message = stanza as? Martin.Message {
            readProposal(message)
        } else if let iq = stanza as? Iq {
            readTermination(iq)
        }
    }

    /// When the proposal was sent, if the server held it back; nil for a live one.
    func delayedProposalDate(sid: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return proposalDates.removeValue(forKey: sid)
    }

    /// The Jingle reason element name the other side gave for ending the session, if any.
    func terminationReason(sid: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return reasons.removeValue(forKey: sid)
    }

    /// The free-text explanation that came with the reason, if any. Read it before `terminationReason`.
    func terminationText(sid: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return reasonTexts.removeValue(forKey: sid)
    }

    private func readProposal(_ message: Martin.Message) {
        guard case .propose(let sid, _)? = message.jingleMessageInitiationAction,
              let delay = message.element.firstChild(name: "delay", xmlns: "urn:xmpp:delay"),
              let stamp = Delay(element: delay).stamp else { return }
        lock.lock()
        proposalDates[sid] = stamp
        // Entries are consumed right after; this only bounds the damage if one never is.
        if proposalDates.count > 64 { proposalDates.removeAll() }
        lock.unlock()
    }

    private func readTermination(_ iq: Iq) {
        guard let jingle = iq.firstChild(name: "jingle", xmlns: JingleModule.XMLNS),
              jingle.getAttribute("action") == "session-terminate",
              let sid = jingle.getAttribute("sid"),
              let reason = jingle.firstChild(name: "reason")?.firstChild(where: { $0.name != "text" })?.name else { return }
        let text = jingle.firstChild(name: "reason")?.firstChild(name: "text")?.value
        lock.lock()
        reasons[sid] = reason
        reasonTexts[sid] = text.map { String($0.prefix(200)) }
        if reasons.count > 64 {
            reasons.removeAll()
            reasonTexts.removeAll()
        }
        lock.unlock()
    }
}
