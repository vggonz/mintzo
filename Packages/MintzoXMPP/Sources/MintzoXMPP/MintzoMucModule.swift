import Foundation
import Martin

/// Martin's room module without its invitation handling.
///
/// Martin reads the `jid` of a direct invitation with a force unwrap, so a message with an empty
/// `<x xmlns='jabber:x:conference'/>` from anyone would crash the app. Invitations are read, with checks,
/// by `MintzoMessageModule`; everything else (presence and room messages) still goes through Martin.
final class MintzoMucModule: MucModule {
    private static let directInvitation = "jabber:x:conference"
    private static let mucUser = "http://jabber.org/protocol/muc#user"

    override func process(stanza: Stanza) throws {
        if let message = stanza as? Martin.Message, Self.isInvitationRelated(message) { return }
        try super.process(stanza: stanza)
    }

    private static func isInvitationRelated(_ message: Martin.Message) -> Bool {
        if message.element.findChild(name: "x", xmlns: directInvitation) != nil { return true }
        guard let user = message.element.findChild(name: "x", xmlns: mucUser) else { return false }
        return user.findChild(name: "invite") != nil || user.findChild(name: "decline") != nil
    }

    // MARK: Administration (XEP-0045 §9)

    private static let adminNamespace = "http://jabber.org/protocol/muc#admin"

    /// Everybody the room lists under `affiliation`. The room decides who may ask.
    func affiliates(of room: Martin.JID, affiliation: String) async throws -> [(jid: String, nickname: String?)] {
        let iq = Iq()
        iq.type = .get
        iq.to = room
        let query = Element(name: "query", xmlns: Self.adminNamespace)
        query.addChild(Element(name: "item", attributes: ["affiliation": affiliation]))
        iq.addChild(query)
        let response = try await write(iq: iq, timeout: 20)
        let items = response.findChild(name: "query", xmlns: Self.adminNamespace)?.getChildren(name: "item") ?? []
        return items.compactMap { item in
            guard let jid = item.getAttribute("jid") else { return nil }
            return (jid, item.getAttribute("nick"))
        }
    }

    /// Changes what a person may do in the room for good, by address. `affiliation` is a XEP-0045 value.
    func setAffiliation(of jid: String, to affiliation: String, reason: String?, in room: Martin.JID) async throws {
        try await change(item: ["jid": jid, "affiliation": affiliation], reason: reason, in: room)
    }

    /// Removes an occupant from the room for now; they may come back.
    func kick(nickname: String, reason: String?, from room: Martin.JID) async throws {
        try await change(item: ["nick": nickname, "role": "none"], reason: reason, in: room)
    }

    private func change(item attributes: [String: String], reason: String?, in room: Martin.JID) async throws {
        let iq = Iq()
        iq.type = .set
        iq.to = room
        let query = Element(name: "query", xmlns: Self.adminNamespace)
        let item = Element(name: "item", attributes: attributes)
        if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            item.addChild(Element(name: "reason", cdata: reason))
        }
        query.addChild(item)
        iq.addChild(query)
        try await write(iq: iq, timeout: 20)
    }
}
