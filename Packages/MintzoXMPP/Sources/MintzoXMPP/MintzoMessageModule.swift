import Foundation
import Martin
import MintzoCore

/// Reads and writes one-to-one and room messages and what goes with them: delivery receipts (XEP-0184), chat markers
/// (XEP-0333), chat states (XEP-0085), message carbons (XEP-0280), room subjects, invitations (XEP-0045, XEP-0249)
/// and occupant ids (XEP-0421).
///
/// Martin's own message, carbons and receipts modules are deliberately not used: they open a conversation
/// object for every sender, answer receipt requests from anyone, and accept carbons without checking
/// who sent the wrapper. Here every inbound stanza is reduced to an `InboundMessage` and interpreted by
/// `MessageInterpreter` in MintzoCore, where the rules are tested.
final class MintzoMessageModule: XmppModuleBase, XmppModule {
    static let ID = "mintzo:messages"
    static let IDENTIFIER = XmppModuleIdentifier<MintzoMessageModule>()

    private static let carbonsNamespace = "urn:xmpp:carbons:2"
    private static let forwardNamespace = "urn:xmpp:forward:0"
    private static let archiveNamespaces = ["urn:xmpp:mam:1", "urn:xmpp:mam:2"]
    private static let directInvitationNamespace = "jabber:x:conference"
    private static let mucUserNamespace = "http://jabber.org/protocol/muc#user"
    private static let reactionsNamespace = "urn:xmpp:reactions:0"
    private static let outOfBandNamespace = "jabber:x:oob"
    private static let correctionNamespace = "urn:xmpp:message-correct:0"
    private static let retractionNamespace = "urn:xmpp:message-retract:1"
    private static let moderationNamespace = "urn:xmpp:message-moderate:1"
    private static let fallbackNamespace = "urn:xmpp:fallback:0"
    private static let replyNamespace = "urn:xmpp:reply:0"

    let criteria = Criteria.name("message")
    // Chat states are advertised by ChatStateNotificationsModule.
    let features = [
        "urn:xmpp:receipts", "urn:xmpp:chat-markers:0", "urn:xmpp:reactions:0", "urn:xmpp:message-correct:0",
        "urn:xmpp:message-retract:1", "urn:xmpp:reply:0", "urn:xmpp:styling:0",
    ]

    /// Called on Martin's queue for each message; it must only hand the work over.
    private let onInbound: @Sendable (InboundMessage, MessageOrigin) -> Void
    private let omemo: OMEMOService?
    /// Live room messages are dropped before they are decrypted. The notification extension reads rooms from their
    /// archives, and a message decrypted here and then dropped would use up its key for good. A resumed session is the
    /// exception (`processResumed`): what it holds for the app is taken in live, in order, and only what is stored is
    /// acknowledged.
    private let ignoresLiveRooms: Bool
    /// Nothing that arrives is read. The share extension only writes; a message it decrypted and could not keep would be
    /// lost, because its key is used up.
    private let ignoresInbound: Bool
    /// Looks at what a room sends back about our own messages, even when everything else is ignored.
    private let echoes: RoomEchoes?
    /// Called on Martin's queue with a room's address when the room says its configuration changed.
    private let onRoomConfigurationChanged: (@Sendable (String) -> Void)?

    init(
        omemo: OMEMOService?, ignoresLiveRooms: Bool = false, ignoresInbound: Bool = false, echoes: RoomEchoes? = nil,
        onRoomConfigurationChanged: (@Sendable (String) -> Void)? = nil,
        onInbound: @escaping @Sendable (InboundMessage, MessageOrigin) -> Void
    ) {
        self.omemo = omemo
        self.ignoresLiveRooms = ignoresLiveRooms
        self.ignoresInbound = ignoresInbound
        self.echoes = echoes
        self.onRoomConfigurationChanged = onRoomConfigurationChanged
        self.onInbound = onInbound
        super.init()
    }

    // MARK: Receiving

    func process(stanza: Stanza) throws {
        read(stanza, includingRooms: !ignoresLiveRooms, to: onInbound)
    }

    /// Reads a stanza of a session that was resumed, rooms included, and returns what it says instead of handing it to
    /// the module's receiver: the extension reads these one at a time, and acknowledges each once it is stored. Nothing
    /// else will hand the app what a room said while it was away, as the stanza is gone from the server by then.
    func processResumed(stanza: Stanza) -> (message: InboundMessage, origin: MessageOrigin)? {
        let found = Found()
        read(stanza, includingRooms: true) { message, origin in found.keep(message, origin) }
        return found.value
    }

    private final class Found: @unchecked Sendable {
        private(set) var value: (message: InboundMessage, origin: MessageOrigin)?

        func keep(_ message: InboundMessage, _ origin: MessageOrigin) {
            if value == nil { value = (message, origin) }
        }
    }

    private func read(
        _ stanza: Stanza, includingRooms: Bool, to handler: @Sendable (InboundMessage, MessageOrigin) -> Void
    ) {
        if let echoes, let message = stanza as? Martin.Message { echoes.consider(message) }
        guard !ignoresInbound, let message = stanza as? Martin.Message, let me = context?.userBareJid else { return }
        if !includingRooms, message.type == .groupchat { return }

        // Archive results are delivered through MessageArchiveManagementModule.
        if message.element.findChild(where: { Self.archiveNamespaces.contains($0.xmlns ?? "") }) != nil { return }

        if let room = Self.roomWithNewConfiguration(message) { onRoomConfigurationChanged?(room) }

        // A `<private/>` marker (XEP-0280 §6) only asks servers not to copy the message; it is still a normal message.
        if let carbon = message.element.findChild(where: { $0.xmlns == Self.carbonsNamespace && ($0.name == "received" || $0.name == "sent") }) {
            processCarbon(carbon, wrapper: message, me: me, to: handler)
            return
        }
        deliver(message, origin: .live, to: handler)
    }

    /// The room that announced a change of its configuration with status 104 (XEP-0045), which is also how a room
    /// says its picture changed (XEP-0486). Only a message from the room itself counts, not from one of its occupants.
    static func roomWithNewConfiguration(_ message: Martin.Message) -> String? {
        guard message.type == .groupchat, let from = message.from, from.resource == nil,
            let user = message.element.findChild(name: "x", xmlns: mucUserNamespace),
            user.getChildren(name: "status").contains(where: { $0.getAttribute("code") == "104" })
        else { return nil }
        return from.bareJid.description
    }

    private func processCarbon(
        _ carbon: Element, wrapper: Martin.Message, me: BareJID, to handler: @Sendable (InboundMessage, MessageOrigin) -> Void
    ) {
        // Only our own server may forward messages to us; anything else is a contact pretending to be it.
        guard wrapper.from?.bareJid == me else { return }
        let origin: MessageOrigin
        switch carbon.name {
        case "received": origin = .carbonReceived
        case "sent": origin = .carbonSent
        default: return
        }
        guard let forwarded = carbon.findChild(name: "forwarded", xmlns: Self.forwardNamespace),
            let inner = forwarded.findChild(name: "message")
        else { return }
        if inner.findChild(xmlns: JingleModule.MESSAGE_INITIATION_XMLNS) != nil {
            forwardCallSignal(Martin.Message(elem: inner), origin: origin, me: me)
            return
        }
        deliver(Martin.Message(elem: inner), origin: origin, to: handler)
    }

    /// A call proposal (XEP-0353) reaches devices that are not the preferred one for our address only as a carbon, and
    /// so does the news that another device of ours answered or declined. Martin's Jingle module only looks at
    /// top-level messages, so the forwarded one is handed to it here.
    private func forwardCallSignal(_ message: Martin.Message, origin: MessageOrigin, me: BareJID) {
        guard let context, let jingle = context.moduleOrNil(.jingle) else { return }
        switch origin {
        case .carbonReceived:
            break
        case .carbonSent:
            // Only our own devices answer for us; what we sent to others is of no use here.
            guard message.from?.bareJid == me else { return }
            switch message.jingleMessageInitiationAction {
            case .proceed(let id)?: message.jingleMessageInitiationAction = .accept(id: id)
            case .reject?: break
            default: return
            }
        default:
            return
        }
        try? context.moduleOrNil(CallSignalGate.IDENTIFIER)?.process(stanza: message)
        try? jingle.process(stanza: message)
    }

    private func deliver(
        _ message: Martin.Message, origin: MessageOrigin, to handler: @Sendable (InboundMessage, MessageOrigin) -> Void
    ) {
        Self.deliver(message, origin: origin, omemo: omemo, to: handler)
    }

    /// Hands a stanza on as an `InboundMessage`, decrypting OMEMO content first. Also used for archive results.
    static func deliver(
        _ message: Martin.Message, origin: MessageOrigin, omemo: OMEMOService?,
        to handler: @Sendable (InboundMessage, MessageOrigin) -> Void
    ) {
        guard OMEMOService.isOMEMO(message) else {
            handler(inbound(from: message), origin)
            return
        }
        // Without OMEMO support the content is shown as unreadable, as for any other unknown encryption.
        guard let omemo else {
            handler(inbound(from: message), origin)
            return
        }
        let decoded = message.type == .groupchat
            ? omemo.inboundGroup(from: message, origin: origin)
            : omemo.inbound(from: message, origin: origin)
        if let decoded { handler(decoded, origin) }
    }

    /// Converts a stanza (live, forwarded in a carbon or taken out of an archive result) into library-free data.
    static func inbound(from message: Martin.Message) -> InboundMessage {
        var marker: ChatMarkerKind?
        var markerId: String?
        switch message.chatMarkers {
        case .received(let id): (marker, markerId) = (.received, id)
        case .displayed(let id): (marker, markerId) = (.displayed, id)
        case .acknowledged(let id): (marker, markerId) = (.acknowledged, id)
        case nil: break
        }

        var receiptRequested = false
        var receiptReceivedId: String?
        switch message.messageDelivery {
        case .request: receiptRequested = true
        case .received(let id): receiptReceivedId = id
        case nil: break
        }

        var stanzaIds: [String: String] = [:]
        for (by, id) in message.stanzaId ?? [:] { stanzaIds[by.description] = id }

        let isGroupRelated = message.element.findChild(name: "x", xmlns: Self.directInvitationNamespace) != nil
            || message.element.findChild(name: "x", xmlns: Self.mucUserNamespace) != nil

        var subject = message.subject
        if subject == nil, message.element.findChild(name: "subject") != nil { subject = "" }

        return InboundMessage(
            id: message.id,
            type: message.type?.rawValue,
            from: message.from.flatMap { MintzoCore.JID($0.description) },
            to: message.to.flatMap { MintzoCore.JID($0.description) },
            body: message.body,
            originId: message.originId,
            stanzaIds: stanzaIds,
            delay: message.delay?.stamp,
            receiptRequested: receiptRequested,
            receiptReceivedId: receiptReceivedId,
            marker: marker,
            markerId: markerId,
            isMarkable: message.isMarkable,
            chatState: message.chatState.flatMap { ChatStateKind(rawValue: $0.rawValue) },
            isGroupRelated: isGroupRelated,
            encryption: encryptionProtocol(of: message),
            subject: subject,
            invitation: invitation(in: message),
            occupantId: message.element.findChild(name: "occupant-id", xmlns: "urn:xmpp:occupant-id:0")?.getAttribute("id"),
            reactions: reactions(in: message),
            oobUrl: message.element.findChild(name: "x", xmlns: outOfBandNamespace)?.findChild(name: "url")?.value,
            replaceId: message.element.findChild(name: "replace", xmlns: correctionNamespace)?.getAttribute("id")
                .flatMap { $0.isEmpty ? nil : $0 },
            retraction: retraction(in: message),
            isTombstone: message.element.findChild(name: "retracted", xmlns: retractionNamespace) != nil,
            reply: reply(in: message),
            callSignal: callSignal(in: message))
    }

    /// XEP-0353: a call proposal, or what became of one, in a stanza of the account's own session: the message itself or
    /// the one a carbon copy (XEP-0280) forwards, with whoever sent it. The extension reads these live, as Martin's
    /// Jingle module is not there.
    static func liveCallSignal(in message: Martin.Message, me: BareJID) -> (signal: CallSignal, from: MintzoCore.JID?)? {
        var inner = message
        if let carbon = message.element.findChild(where: {
            $0.xmlns == carbonsNamespace && ($0.name == "received" || $0.name == "sent")
        }) {
            // Only our own server may forward messages to us.
            guard message.from?.bareJid == me,
                let forwarded = carbon.findChild(name: "forwarded", xmlns: forwardNamespace),
                let element = forwarded.findChild(name: "message")
            else { return nil }
            inner = Martin.Message(elem: element)
        }
        guard inner.type != .groupchat, let signal = callSignal(in: inner) else { return nil }
        return (signal, inner.from.flatMap { MintzoCore.JID($0.description) })
    }

    /// XEP-0353: a call proposal, or what became of one. Only the first Jingle namespace Martin knows is read.
    static func callSignal(in message: Martin.Message) -> CallSignal? {
        switch message.jingleMessageInitiationAction {
        case .propose(let sid, let descriptions)?:
            return CallSignal(sid: sid, action: .propose(media: descriptions.compactMap { CallMediaKind(rawValue: $0.media) }))
        case .retract(let sid)?: return CallSignal(sid: sid, action: .retract)
        case .proceed(let sid)?: return CallSignal(sid: sid, action: .proceed)
        case .accept(let sid)?: return CallSignal(sid: sid, action: .accept)
        case .reject(let sid)?: return CallSignal(sid: sid, action: .reject)
        case nil: return nil
        }
    }

    /// XEP-0461: the message this one answers, and where the quote for clients without support sits (XEP-0428).
    private static func reply(in message: Martin.Message) -> InboundReply? {
        guard let element = message.element.findChild(name: "reply", xmlns: replyNamespace),
            let id = element.getAttribute("id"), !id.isEmpty
        else { return nil }
        let fallback = message.element.findChild(where: {
            $0.name == "fallback" && $0.xmlns == fallbackNamespace && $0.getAttribute("for") == replyNamespace
        })
        let range = fallback?.findChild(name: "body")
        return InboundReply(
            id: id, fallbackStart: range?.getAttribute("start").flatMap { Int($0) },
            fallbackEnd: range?.getAttribute("end").flatMap { Int($0) })
    }

    /// XEP-0424 (and XEP-0425 for a room taking a message down): a request to take a message back.
    private static func retraction(in message: Martin.Message) -> InboundRetraction? {
        guard let element = message.element.findChild(name: "retract", xmlns: retractionNamespace),
            let target = element.getAttribute("id"), !target.isEmpty
        else { return nil }
        return InboundRetraction(
            targetId: target, isModeration: element.findChild(name: "moderated", xmlns: moderationNamespace) != nil)
    }

    /// XEP-0444: the full set of emojis one person has on one message.
    private static func reactions(in message: Martin.Message) -> InboundReactions? {
        guard let element = message.element.findChild(name: "reactions", xmlns: reactionsNamespace),
            let target = element.getAttribute("id"), !target.isEmpty
        else { return nil }
        let emojis = element.children.filter { $0.name == "reaction" }.compactMap { $0.value?.trimmingCharacters(in: .whitespacesAndNewlines) }
        return InboundReactions(targetId: target, emojis: emojis)
    }

    /// A direct invitation (XEP-0249) comes from the person inviting; a mediated one (XEP-0045 §7.8.2) from the room.
    /// The inviter of a direct one is always the sender of the stanza, since the payload carries no inviter and a
    /// claimed one would be forgeable. The inviter of a mediated one is written by the room service, so it is taken
    /// only from a stanza sent by a bare JID: a contact (who always has a resource) cannot pose as a room.
    private static func invitation(in message: Martin.Message) -> InboundInvitation? {
        if let direct = message.element.findChild(name: "x", xmlns: directInvitationNamespace),
            let room = direct.getAttribute("jid"), !room.isEmpty
        {
            return InboundInvitation(
                roomJid: room, inviter: message.from?.bareJid.description,
                reason: direct.getAttribute("reason"), password: direct.getAttribute("password"))
        }
        if let user = message.element.findChild(name: "x", xmlns: mucUserNamespace),
            let invite = user.findChild(name: "invite"), let from = message.from, from.resource == nil
        {
            return InboundInvitation(
                roomJid: from.bareJid.description, inviter: invite.getAttribute("from"),
                reason: invite.findChild(name: "reason")?.value, password: user.findChild(name: "password")?.value)
        }
        return nil
    }

    /// The end-to-end encryption protocol that carries the content of a message, or `nil` for plaintext and for
    /// key-exchange messages without a payload. Other clients put a fallback text in the body (and an XEP-0380
    /// hint) for clients that cannot decrypt, which must not be shown as if it were the message.
    private static func encryptionProtocol(of message: Martin.Message) -> String? {
        let element = message.element
        for namespace in ["eu.siacs.conversations.axolotl", "urn:xmpp:omemo:2"] {
            if let encrypted = element.findChild(name: "encrypted", xmlns: namespace) {
                return encrypted.findChild(name: "payload") != nil ? namespace : nil
            }
        }
        if element.findChild(name: "openpgp", xmlns: "urn:xmpp:openpgp:0") != nil { return "urn:xmpp:openpgp:0" }
        if element.findChild(name: "x", xmlns: "jabber:x:encrypted") != nil { return "jabber:x:encrypted" }
        if let hint = element.findChild(name: "encryption", xmlns: "urn:xmpp:eme:0"), message.body?.isEmpty == false {
            return hint.getAttribute("namespace") ?? "urn:xmpp:eme:0"
        }
        return nil
    }

    // MARK: Sending

    /// Hands a stored message to the server. Success means the stanza was written, not that anyone received it.
    /// An encrypted message is never sent in the clear: when it cannot be encrypted this throws instead.
    /// For an encrypted group message `members` are the people who should be able to read it; the result lists
    /// those the message could not be encrypted for.
    @discardableResult
    func send(_ item: OutgoingItem, members: [String] = []) async throws -> [String] {
        let message = Martin.Message()
        message.to = recipient(of: item.conversationJid)
        message.id = item.message.stanzaId
        message.originId = item.message.stanzaId
        message.body = item.message.body
        // A file goes as a link in the body. Without encryption an out-of-band element (XEP-0066) says so too; with
        // it, that element would sit in the clear next to the encrypted payload, so it is left out.
        if let file = item.attachments.first(where: { $0.isUploaded }) {
            message.body = file.shareLink
            if file.encryptionSecret == nil {
                let oob = Element(name: "x", xmlns: Self.outOfBandNamespace)
                oob.addChild(Element(name: "url", cdata: file.url))
                message.addChild(oob)
            }
        }
        // A reply names the message it answers. The quote in front of the text is for clients that do not know replies.
        if let replyId = item.message.replyToStanzaId, item.attachments.isEmpty {
            let reply = Element(name: "reply", xmlns: Self.replyNamespace)
            if let author = item.message.replyToJid { reply.setAttribute("to", value: author) }
            reply.setAttribute("id", value: replyId)
            message.addChild(reply)
            if let quote = item.message.replyQuote, !quote.isEmpty {
                message.body = quote + item.message.body
                let range = Element(name: "body")
                range.setAttribute("start", value: "0")
                range.setAttribute("end", value: String(ReplyFallback.length(of: quote)))
                let fallback = Element(name: "fallback", xmlns: Self.fallbackNamespace)
                fallback.setAttribute("for", value: Self.replyNamespace)
                fallback.addChild(range)
                message.addChild(fallback)
            }
        }
        // In a room receipts and markers would make every occupant answer; the room's reflection confirms delivery.
        if item.kind != .groupchat {
            message.messageDelivery = .request
            message.isMarkable = true
            message.chatState = .active
        }
        return try await transmit(
            message, to: item.conversationJid, kind: item.kind, encrypted: item.message.isEncrypted, members: members)
    }

    /// Writes a message to a person or a room, encrypting it first when asked to. It is never sent in the clear
    /// when encryption was asked for. The result lists the members of a room it could not be encrypted for.
    private func transmit(
        _ message: Martin.Message, to conversation: String, kind: ConversationKind, encrypted: Bool, members: [String]
    ) async throws -> [String] {
        if kind == .groupchat {
            message.type = .groupchat
            guard encrypted else {
                try await write(stanza: message)
                return []
            }
            guard let omemo else { throw OMEMOSendFailure.unavailable }
            let result = try await omemo.encryptGroup(message, to: members)
            try await write(stanza: result.message)
            return result.uncovered
        }
        message.type = .chat
        // The store hint (XEP-0334) makes the server keep the message for the devices that are offline now and read the
        // archive later. An encrypted message has no body a server could judge it by.
        if encrypted {
            guard let omemo else { throw OMEMOSendFailure.unavailable }
            let sealed = try await omemo.encrypt(message, to: conversation)
            sealed.hints = [.store]
            try await write(stanza: sealed)
        } else {
            message.hints = [.store]
            try await write(stanza: message)
        }
        return []
    }

    /// Replaces the text of a message we sent (XEP-0308). The correction carries its own id and names the original's;
    /// in an encrypted conversation it is encrypted too, and the reference stays readable next to the payload.
    @discardableResult
    func sendCorrection(_ pending: PendingMessageAction, members: [String] = []) async throws -> [String] {
        let message = Martin.Message()
        message.to = recipient(of: pending.conversationJid)
        message.id = pending.action.stanzaId
        message.originId = pending.action.stanzaId
        message.body = pending.action.body
        let replace = Element(name: "replace", xmlns: Self.correctionNamespace)
        replace.setAttribute("id", value: pending.targetStanzaId)
        message.addChild(replace)
        return try await transmit(
            message, to: pending.conversationJid, kind: pending.conversationKind, encrypted: pending.targetIsEncrypted,
            members: members)
    }

    /// Takes a message we sent back (XEP-0424). It names no content, so it travels in the clear like a reaction; the
    /// body is only for clients that do not know the element (XEP-0428). A room knows the message by the id it gave it.
    func sendRetraction(_ pending: PendingMessageAction) async throws {
        let isRoom = pending.conversationKind == .groupchat
        let message = Martin.Message()
        message.to = recipient(of: pending.conversationJid)
        message.type = isRoom ? .groupchat : .chat
        message.id = pending.action.stanzaId
        let retract = Element(name: "retract", xmlns: Self.retractionNamespace)
        retract.setAttribute("id", value: isRoom ? pending.targetServerId ?? pending.targetStanzaId : pending.targetStanzaId)
        message.addChild(retract)
        let fallback = Element(name: "fallback", xmlns: Self.fallbackNamespace)
        fallback.setAttribute("for", value: Self.retractionNamespace)
        message.addChild(fallback)
        message.body = "/me retracted a previous message, but it's unsupported by your client."
        try await writeStored(message)
    }

    /// Asks a room to take down a message for everyone (XEP-0425). `stanzaId` is the id the room assigned to it.
    func moderate(room: String, stanzaId: String, reason: String?) async throws {
        let iq = Iq()
        iq.type = .set
        iq.to = Martin.JID(room)
        let moderate = Element(name: "moderate", xmlns: Self.moderationNamespace)
        moderate.setAttribute("id", value: stanzaId)
        moderate.addChild(Element(name: "retract", xmlns: Self.retractionNamespace))
        if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            moderate.addChild(Element(name: "reason", cdata: reason))
        }
        iq.addChild(moderate)
        try await write(iq: iq)
    }

    /// Sends the full set of reactions we have on a message (XEP-0444). The target is the message's `id` in a
    /// one-to-one chat and the `stanza-id` given by the room in a group. An empty set takes the reactions back.
    func sendReactions(_ emojis: [String], toMessage targetId: String, in conversation: String, kind: ConversationKind) async throws {
        let message = Martin.Message()
        message.to = recipient(of: conversation)
        message.type = kind == .groupchat ? .groupchat : .chat
        message.id = UUID().uuidString
        let reactions = Element(name: "reactions", xmlns: Self.reactionsNamespace)
        reactions.setAttribute("id", value: targetId)
        for emoji in emojis { reactions.addChild(Element(name: "reaction", cdata: emoji)) }
        message.addChild(reactions)
        try await writeStored(message)
    }

    func sendReceipt(to peer: String, forMessage id: String) async throws {
        let message = Self.chatMessage(to: peer)
        message.messageDelivery = .received(id: id)
        try await writeStored(message)
    }

    func sendMarker(_ kind: ChatMarkerKind, to peer: String, forMessage id: String) async throws {
        let message = Self.chatMessage(to: peer)
        switch kind {
        case .received: message.chatMarkers = .received(id: id)
        case .displayed: message.chatMarkers = .displayed(id: id)
        case .acknowledged: message.chatMarkers = .acknowledged(id: id)
        }
        try await writeStored(message)
    }

    func sendChatState(_ state: ChatStateKind, to peer: String) async throws {
        guard let chatState = ChatState(rawValue: state.rawValue) else { return }
        let message = Self.chatMessage(to: peer)
        message.chatState = chatState
        message.hints = [.noStore]
        try await write(stanza: message)
    }

    /// Where a message to `conversation` goes. A note to our own bare address is addressed to this session instead:
    /// servers such as Prosody strip `to` from a message a client sends to its own bare address, and clients such as
    /// ConverseJS drop such a message, live and from the archive. With the full address the server keeps `to` in
    /// every copy, and our other devices get it as a carbon or from the archive.
    private func recipient(of conversation: String) -> Martin.JID {
        let address = Martin.JID(conversation)
        if let context, address.resource == nil, address.bareJid == context.userBareJid, let bound = context.boundJid {
            return bound
        }
        return address
    }

    /// An empty chat message to a person, for a receipt, a marker or a chat state to fill in.
    private static func chatMessage(to peer: String) -> Martin.Message {
        let message = Martin.Message()
        message.type = .chat
        message.to = Martin.JID(peer)
        return message
    }

    /// Writes a message with a `store` hint (XEP-0334), so the server archives it for a device that is offline.
    private func writeStored(_ message: Martin.Message) async throws {
        message.hints = [.store]
        try await write(stanza: message)
    }

    /// Asks the server to copy messages to this device too, for the lifetime of the stream (XEP-0280).
    func enableCarbons() async throws {
        let iq = Iq()
        iq.type = .set
        iq.addChild(Element(name: "enable", xmlns: Self.carbonsNamespace))
        try await write(iq: iq)
    }
}
