import Martin

/// Martin's room module without its invitation handling.
///
/// Martin reads the `jid` of a direct invitation with a force unwrap, so a message with an empty
/// `<x xmlns='jabber:x:conference'/>` from anyone would crash the app. Invitations are read, with checks,
/// by `MintzaMessageModule`; everything else (presence and room messages) still goes through Martin.
final class MintzaMucModule: MucModule {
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
}
