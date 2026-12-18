import Foundation
import Martin
import MintzaCore
import os

/// Entity time (XEP-0202): tells a contact what time it is for us, when the user allows it, and asks for theirs.
///
/// Our clock is only given to people who receive our presence (roster subscription `from` or `both`), never to
/// strangers, and not at all while sharing is switched off.
final class MintzaTimeModule: XmppModuleBase, AbstractIQModule {
    static let ID = "mintza:time"
    static let IDENTIFIER = XmppModuleIdentifier<MintzaTimeModule>()
    private static let namespace = "urn:xmpp:time"

    let criteria = Criteria.name("iq").add(Criteria.name("time", xmlns: namespace))
    let features = [namespace]

    private let sharing = OSAllocatedUnfairLock(initialState: false)

    /// Whether contacts may ask for our local time.
    var sharesTime: Bool {
        get { sharing.withLock { $0 } }
        set { sharing.withLock { $0 = newValue } }
    }

    // MARK: Answering

    func processGet(stanza: Stanza) throws {
        guard sharesTime, let from = stanza.from, let context, isSubscribedToUs(from, context: context) else {
            throw ErrorCondition.service_unavailable
        }
        let result = stanza.makeResult(type: StanzaType.result)
        let time = Element(name: "time", xmlns: Self.namespace)
        time.addChild(Element(name: "tzo", cdata: EntityTime.offsetText(TimeZone.current.secondsFromGMT())))
        time.addChild(Element(name: "utc", cdata: ISO8601DateFormatter().string(from: Date())))
        result.addChild(time)
        write(result)
    }

    func processSet(stanza: Stanza) throws {
        throw ErrorCondition.not_allowed
    }

    private func isSubscribedToUs(_ jid: Martin.JID, context: Context) -> Bool {
        guard let item = context.module(.roster).rosterManager.item(for: context, jid: jid) else { return false }
        return item.subscription.isFrom
    }

    // MARK: Asking

    /// The time a contact's device reports, or `nil` when they don't share it.
    func time(of jid: Martin.JID) async throws -> EntityTime? {
        let iq = Iq()
        iq.type = .get
        iq.to = jid
        iq.addChild(Element(name: "time", xmlns: Self.namespace))
        let response = try await write(iq: iq, timeout: 15)
        guard let time = response.findChild(name: "time", xmlns: Self.namespace),
            let offsetText = time.findChild(name: "tzo")?.value, let offset = EntityTime.offset(from: offsetText)
        else { return nil }
        let stamp = time.findChild(name: "utc")?.value.flatMap { ISO8601DateFormatter().date(from: $0) }
        return EntityTime(utc: stamp ?? Date(), offset: offset)
    }
}
