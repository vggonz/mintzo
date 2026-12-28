import Foundation

/// Chat state notification (XEP-0085).
public enum ChatStateKind: String, Sendable, Equatable {
    case active
    case composing
    case paused
    case inactive
    case gone
}

/// Chat marker (XEP-0333).
public enum ChatMarkerKind: String, Sendable, Equatable {
    case received
    case displayed
    case acknowledged
}

/// What an XMPP library found in a `<message/>`, without any library types so it can be interpreted and tested anywhere.
public struct InboundMessage: Sendable, Equatable {
    public var id: String?
    /// The `type` attribute: `chat`, `normal`, `groupchat`, `headline` or `error`.
    public var type: String?
    public var from: JID?
    public var to: JID?
    public var body: String?
    public var originId: String?
    /// XEP-0359 `stanza-id` elements: the entity that assigned the id (`by`, bare address) → the id.
    public var stanzaIds: [String: String]
    public var delay: Date?
    /// XEP-0184 `<request/>`.
    public var receiptRequested: Bool
    /// XEP-0184 `<received id=…/>`.
    public var receiptReceivedId: String?
    public var marker: ChatMarkerKind?
    public var markerId: String?
    /// XEP-0333 `<markable/>`.
    public var isMarkable: Bool
    public var chatState: ChatStateKind?
    /// Group chat traffic (invitations, private messages from a room) that is handled with group chats.
    public var isGroupRelated: Bool
    /// Namespace of the end-to-end encryption protocol that carries the content (for example OMEMO), if any.
    /// Set only when there is encrypted content to show: key-exchange messages without a payload leave it `nil`.
    public var encryption: String?
    /// The content arrived end-to-end encrypted and `body` is the decrypted text.
    public var isDecrypted: Bool
    /// The text of a `<subject/>` (XEP-0045 §8.1); empty when the room's subject was cleared. `nil` if there is none.
    public var subject: String?
    /// An invitation to a room (XEP-0249 direct or XEP-0045 mediated).
    public var invitation: InboundInvitation?
    /// XEP-0421 `occupant-id`: a stable pseudonym of the sender in a room, assigned by the room.
    public var occupantId: String?
    /// XEP-0444 `<reactions/>`: the sender's full set of reactions to one message.
    public var reactions: InboundReactions?
    /// XEP-0066 `<x xmlns='jabber:x:oob'><url/>`: a file the message shares.
    public var oobUrl: String?
    /// XEP-0308 `<replace id=…/>`: this message is the corrected text of the earlier message with that `id`.
    public var replaceId: String?
    /// XEP-0424 `<retract/>`: the sender (or, in a room, a moderator, XEP-0425) takes an earlier message back.
    public var retraction: InboundRetraction?
    /// XEP-0424 `<retracted/>`: an archive kept this message's place after it was retracted, without its content.
    public var isTombstone: Bool
    /// XEP-0461 `<reply/>`: this message answers an earlier one.
    public var reply: InboundReply?
    /// XEP-0353: the message is a call proposal, or news about one.
    public var callSignal: CallSignal?

    public init(
        id: String? = nil, type: String? = nil, from: JID? = nil, to: JID? = nil, body: String? = nil,
        originId: String? = nil, stanzaIds: [String: String] = [:], delay: Date? = nil,
        receiptRequested: Bool = false, receiptReceivedId: String? = nil, marker: ChatMarkerKind? = nil,
        markerId: String? = nil, isMarkable: Bool = false, chatState: ChatStateKind? = nil,
        isGroupRelated: Bool = false, encryption: String? = nil, isDecrypted: Bool = false,
        subject: String? = nil, invitation: InboundInvitation? = nil, occupantId: String? = nil,
        reactions: InboundReactions? = nil, oobUrl: String? = nil, replaceId: String? = nil,
        retraction: InboundRetraction? = nil, isTombstone: Bool = false, reply: InboundReply? = nil,
        callSignal: CallSignal? = nil
    ) {
        self.id = id
        self.type = type
        self.from = from
        self.to = to
        self.body = body
        self.originId = originId
        self.stanzaIds = stanzaIds
        self.delay = delay
        self.receiptRequested = receiptRequested
        self.receiptReceivedId = receiptReceivedId
        self.marker = marker
        self.markerId = markerId
        self.isMarkable = isMarkable
        self.chatState = chatState
        self.isGroupRelated = isGroupRelated
        self.encryption = encryption
        self.isDecrypted = isDecrypted
        self.subject = subject
        self.invitation = invitation
        self.occupantId = occupantId
        self.reactions = reactions
        self.oobUrl = oobUrl
        self.replaceId = replaceId
        self.retraction = retraction
        self.isTombstone = isTombstone
        self.reply = reply
        self.callSignal = callSignal
    }
}

/// The message a reply answers (XEP-0461), and where its compatibility quote (XEP-0428) sits in the text.
public struct InboundReply: Sendable, Equatable {
    /// The `id` of the message in a one-to-one chat; the `stanza-id` assigned by the room in a group.
    public var id: String
    /// The `<fallback/>` range, in Unicode code points, when the sender included a quote.
    public var fallbackStart: Int?
    public var fallbackEnd: Int?
    /// The quote once it has been taken out of the text.
    public var quote: String?

    public init(id: String, fallbackStart: Int? = nil, fallbackEnd: Int? = nil, quote: String? = nil) {
        self.id = id
        self.fallbackStart = fallbackStart
        self.fallbackEnd = fallbackEnd
        self.quote = quote
    }
}

/// A request to take a message back (XEP-0424).
public struct InboundRetraction: Sendable, Equatable {
    /// The `id` of the message in a one-to-one chat; the `stanza-id` assigned by the room in a group.
    public var targetId: String
    /// A `<moderated/>` element, which only the room itself may send (XEP-0425).
    public var isModeration: Bool

    public init(targetId: String, isModeration: Bool = false) {
        self.targetId = targetId
        self.isModeration = isModeration
    }
}

/// The reactions of one person to one message (XEP-0444). An empty set takes them all back.
public struct InboundReactions: Sendable, Equatable {
    /// The `id` of the message in a one-to-one chat; the `stanza-id` assigned by the room in a group.
    public var targetId: String
    public var emojis: [String]

    public init(targetId: String, emojis: [String]) {
        self.targetId = targetId
        self.emojis = emojis
    }
}

/// An invitation to join a room, as found in a message.
public struct InboundInvitation: Sendable, Equatable {
    public var roomJid: String
    /// Who invited us, when the message says so.
    public var inviter: String?
    public var reason: String?
    public var password: String?

    public init(roomJid: String, inviter: String? = nil, reason: String? = nil, password: String? = nil) {
        self.roomJid = roomJid
        self.inviter = inviter
        self.reason = reason
        self.password = password
    }
}

/// How a message reached us. It decides who sent it, whether it is new, and whether to acknowledge it.
public enum MessageOrigin: Sendable, Equatable {
    case live
    /// A copy (XEP-0280) of a message received by another of our devices.
    case carbonReceived
    /// A copy (XEP-0280) of a message sent by another of our devices.
    case carbonSent
    /// A result of an archive query (XEP-0313). `isCatchUp` is true for messages that arrived while we were
    /// away; older history requested by the user or at first launch is not new.
    case archive(id: String, timestamp: Date?, isCatchUp: Bool)

    var archiveId: String? {
        if case .archive(let id, _, _) = self { return id }
        return nil
    }

    var archiveTimestamp: Date? {
        if case .archive(_, let timestamp, _) = self { return timestamp }
        return nil
    }
}

/// Answer owed to the sender of a message.
public struct Acknowledgement: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// XEP-0184 `<received/>`.
        case deliveryReceipt
        /// XEP-0333 `<received/>` marker, for senders that only asked for markers.
        case chatMarker
    }

    public var kind: Kind
    /// Bare address of the sender.
    public var peer: String
    public var stanzaId: String

    public init(kind: Kind, peer: String, stanzaId: String) {
        self.kind = kind
        self.peer = peer
        self.stanzaId = stanzaId
    }
}

public enum InboundEvent: Sendable, Equatable {
    case message(IncomingMessage, acknowledgement: Acknowledgement?)
    /// The peer's client got one of our messages.
    case delivered(conversationJid: String, stanzaId: String)
    /// The peer's user saw one of our messages (and every older one).
    case displayed(conversationJid: String, stanzaId: String)
    /// The server or the peer's server rejected one of our messages.
    case failed(conversationJid: String, stanzaId: String)
    case chatState(peer: String, state: ChatStateKind)
    /// A room announced its subject (`nil`: it was cleared).
    case roomSubject(roomJid: String, subject: String?)
    case invitation(RoomInvitation)
    /// Someone set the reactions they have on a message; `senderKey` tells who (see `ChatStore.applyReactions`), and
    /// `senderNick` is how a room names them.
    case reactions(
        conversationJid: String, target: ReactionTarget, senderKey: String, emojis: [String], at: Date,
        senderNick: String? = nil)
    /// Someone took a message back. `senderJid` is who may do that (the author), `nil` for a moderator's action. In a
    /// room that gives occupant ids it is the author's `OccupantKey`, as a nickname can pass to somebody else.
    case retraction(conversationJid: String, targetId: String, senderJid: String?)
}

/// How a room occupant that the room gave an `occupant-id` (XEP-0421) is named in the events and the store: by that
/// id, which a nickname taken over by somebody else cannot inherit, never by the nickname.
enum OccupantKey {
    private static let prefix = "occupant:"

    static func key(for id: String) -> String { prefix + id }

    static func id(in key: String) -> String? {
        guard key.hasPrefix(prefix), key.count > prefix.count else { return nil }
        return String(key.dropFirst(prefix.count))
    }
}

/// Turns what arrived in a `<message/>` into domain events. Pure, so the rules are covered by Linux tests.
public struct MessageInterpreter: Sendable {
    public let accountId: Int64
    public let me: JID

    public init(accountId: Int64, me: JID) {
        self.accountId = accountId
        self.me = me.bare
    }

    /// `roomNicknames` maps the address of each room we are in to our nickname there; it tells our own messages
    /// (reflected by the room) from everybody else's.
    public func interpret(
        _ message: InboundMessage, origin: MessageOrigin, now: Date = Date(), roomNicknames: [String: String] = [:]
    ) -> [InboundEvent] {
        var message = message
        message.splitReplyFallback()
        if let invitation = message.invitation { return interpretInvitation(invitation, origin: origin, now: now) }
        if message.type == "groupchat" {
            return interpretGroupMessage(message, origin: origin, now: now, roomNicknames: roomNicknames)
        }
        if message.isGroupRelated { return [] }
        switch message.type {
        case "headline": return []
        case "error": return interpretError(message, origin: origin)
        default: return interpretConversation(message, origin: origin, now: now)
        }
    }

    private func interpretInvitation(_ invitation: InboundInvitation, origin: MessageOrigin, now: Date) -> [InboundEvent] {
        switch origin {
        case .live, .carbonReceived: break
        case .carbonSent, .archive: return []
        }
        guard let room = JID(invitation.roomJid)?.bare, room.local != nil else { return [] }
        let inviter = invitation.inviter.flatMap { JID($0)?.bare }
        guard inviter != me else { return [] }
        return [.invitation(RoomInvitation(
            accountId: accountId, roomJid: room.bareString, inviter: inviter?.bareString,
            reason: invitation.reason?.isEmpty == false ? invitation.reason : nil,
            password: invitation.password?.isEmpty == false ? invitation.password : nil, receivedAt: now))]
    }

    private func interpretGroupMessage(
        _ message: InboundMessage, origin: MessageOrigin, now: Date, roomNicknames: [String: String]
    ) -> [InboundEvent] {
        guard let from = message.from else { return [] }
        let room = from.bare.bareString
        var events: [InboundEvent] = []

        if let subject = message.subject {
            // The subject also arrives as the last message of the history sent on joining; archives only hold old ones.
            if origin == .live { events.append(.roomSubject(roomJid: room, subject: subject.isEmpty ? nil : subject)) }
            return events
        }
        // Moderation (XEP-0425) comes from the room itself, which is the only one that speaks without a nickname.
        if let retraction = message.retraction, retraction.isModeration, from.resource == nil {
            return [.retraction(conversationJid: room, targetId: retraction.targetId, senderJid: nil)]
        }
        // Messages without a nickname come from the room itself (notices about its configuration), not from a person.
        guard let nick = from.resource else { return [] }

        let isMine = roomNicknames[room] == nick
        // For anybody else the room's id, when it gives one, is what outlives a nickname that somebody else takes over.
        let occupantId = isMine ? nil : message.occupantId.flatMap { $0.isEmpty ? nil : $0 }
        if let retraction = message.retraction {
            // The room reflects our own retraction live; it was applied when the user asked for it.
            if isMine, origin == .live { return [] }
            return [.retraction(
                conversationJid: room, targetId: retraction.targetId,
                senderJid: isMine ? me.bareString : (occupantId.map(OccupantKey.key(for:)) ?? from.description))]
        }
        // Likewise for our own corrections.
        if isMine, origin == .live, message.replaceId != nil { return [] }
        if let reactions = message.reactions {
            // The room reflects our own reactions live; what the user chose was already stored, and applying the
            // reflection could undo a later choice. Our reactions from the archive come from other devices.
            if isMine, origin == .live { return [] }
            let sender = isMine ? me.bareString : (occupantId.map(OccupantKey.key(for:)) ?? from.description)
            return [.reactions(
                conversationJid: room, target: .serverId(reactions.targetId), senderKey: sender,
                emojis: reactions.emojis, at: timestamp(of: message, origin: origin, now: now), senderNick: nick)]
        }

        let unreadable = message.encryption != nil
        // A tombstone of a correction is covered by the tombstone of the message it corrected.
        if message.isTombstone, message.replaceId != nil { return [] }
        let isTombstone = message.isTombstone
        let body = message.body ?? ""
        guard unreadable || isTombstone || !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let shown = ShownContent(of: message, hidden: unreadable || isTombstone)

        let isNew: Bool
        if case .archive(_, _, let isCatchUp) = origin { isNew = isCatchUp } else { isNew = true }

        events.append(.message(IncomingMessage(
            accountId: accountId,
            conversationJid: room,
            kind: .groupchat,
            stanzaId: (isMine ? message.originId ?? message.id : message.id ?? message.originId) ?? UUID().uuidString,
            serverId: origin.archiveId ?? message.stanzaIds[room],
            senderJid: isMine ? me.bareString : from.description,
            senderNick: nick,
            direction: isMine ? .outgoing : .incoming,
            body: shown.body,
            sentAt: message.delay ?? origin.archiveTimestamp ?? now,
            isEncrypted: unreadable || message.isDecrypted,
            replyToStanzaId: shown.replyToStanzaId,
            countsAsUnread: !isMine && isNew && !isTombstone,
            isMarkable: false,
            decryptionFailed: unreadable,
            attachments: shown.attachments,
            replaces: unreadable ? nil : message.replaceId,
            isRetracted: isTombstone,
            replyQuote: shown.replyQuote, occupantId: occupantId), acknowledgement: nil))
        return events
    }

    /// The parts of a message that may be shown. What could not be read (its body is only the fallback text for clients
    /// without support) or was taken back shows nothing.
    private struct ShownContent {
        var body = ""
        var attachments: [AttachmentDraft] = []
        var replyToStanzaId: String?
        var replyQuote: String?

        init(of message: InboundMessage, hidden: Bool) {
            guard !hidden else { return }
            let file = MessageInterpreter.sharedFile(in: message)
            body = file?.remainingBody ?? message.body ?? ""
            attachments = file.map { [$0.draft] } ?? []
            replyToStanzaId = message.reply?.id
            replyQuote = message.reply?.quote
        }
    }

    /// The file a message shares. The out-of-band URL sits outside the encrypted part of an end-to-end encrypted
    /// message, so anybody on the way could have put it there: for those only the decrypted text counts.
    private static func sharedFile(in message: InboundMessage) -> ParsedAttachment? {
        AttachmentLinks.parse(body: message.body, oobUrl: message.isDecrypted ? nil : message.oobUrl)
    }

    /// When the message was written: the time its sender or an archive gave, else now.
    private func timestamp(of message: InboundMessage, origin: MessageOrigin, now: Date) -> Date {
        message.delay ?? origin.archiveTimestamp ?? now
    }

    private func interpretError(_ message: InboundMessage, origin: MessageOrigin) -> [InboundEvent] {
        guard origin == .live, let from = message.from?.bare, from != me, let id = message.id else { return [] }
        return [.failed(conversationJid: from.bareString, stanzaId: id)]
    }

    private func interpretConversation(_ message: InboundMessage, origin: MessageOrigin, now: Date) -> [InboundEvent] {
        guard let direction = direction(of: message, origin: origin) else { return [] }
        let peer: JID?
        switch direction {
        case .outgoing: peer = recipient(of: message, origin: origin)
        case .incoming: peer = message.from?.bare
        }
        guard let peer else { return [] }

        if let reactions = message.reactions {
            return [.reactions(
                conversationJid: peer.bareString, target: .stanzaId(reactions.targetId),
                senderKey: direction == .outgoing ? me.bareString : peer.bareString, emojis: reactions.emojis,
                at: timestamp(of: message, origin: origin, now: now))]
        }

        if let retraction = message.retraction {
            return [.retraction(
                conversationJid: peer.bareString, targetId: retraction.targetId,
                senderJid: direction == .outgoing ? me.bareString : peer.bareString)]
        }

        var events: [InboundEvent] = []

        if direction == .incoming {
            if let id = message.receiptReceivedId, !id.isEmpty {
                events.append(.delivered(conversationJid: peer.bareString, stanzaId: id))
            }
            if let marker = message.marker, let id = message.markerId, !id.isEmpty {
                switch marker {
                case .received: events.append(.delivered(conversationJid: peer.bareString, stanzaId: id))
                case .displayed, .acknowledged: events.append(.displayed(conversationJid: peer.bareString, stanzaId: id))
                }
            }
        }

        let body = message.body ?? ""
        // Encrypted content we cannot read: the body is only the fallback text for clients without support.
        let unreadable = message.encryption != nil
        // The tombstone of a correction is covered by the tombstone of the message it corrected.
        let isTombstone = message.isTombstone && message.replaceId == nil
        let hasContent = unreadable || isTombstone || (!message.isTombstone && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if hasContent {
            let stanzaId = message.id ?? message.originId ?? UUID().uuidString
            let hidden = unreadable || isTombstone
            let shown = ShownContent(of: message, hidden: hidden)

            let isNew: Bool
            switch origin {
            case .live, .carbonReceived: isNew = true
            case .carbonSent: isNew = false
            case .archive(_, _, let isCatchUp): isNew = isCatchUp
            }

            let incoming = IncomingMessage(
                accountId: accountId,
                conversationJid: peer.bareString,
                kind: .chat,
                stanzaId: stanzaId,
                serverId: origin.archiveId ?? message.stanzaIds[me.bareString],
                senderJid: direction == .outgoing ? me.bareString : peer.bareString,
                direction: direction,
                body: shown.body,
                sentAt: message.delay ?? origin.archiveTimestamp ?? now,
                isEncrypted: unreadable || message.isDecrypted,
                replyToStanzaId: shown.replyToStanzaId,
                countsAsUnread: direction == .incoming && isNew && !isTombstone,
                // Nothing was read, so nothing may be reported as read.
                isMarkable: message.isMarkable && !hidden,
                decryptionFailed: unreadable,
                attachments: shown.attachments,
                replaces: unreadable ? nil : message.replaceId,
                isRetracted: isTombstone,
                replyQuote: shown.replyQuote)
            // Nor is it acknowledged as received: the sender would believe the message got through.
            let ack = hidden ? nil : acknowledgement(for: message, peer: peer, direction: direction, origin: origin)
            events.append(.message(incoming, acknowledgement: ack))
        }

        if direction == .incoming, origin == .live {
            if let state = message.chatState {
                events.append(.chatState(peer: peer.bareString, state: state))
            } else if hasContent {
                // A message ends the typing indication of its sender.
                events.append(.chatState(peer: peer.bareString, state: .active))
            }
        }
        return events
    }

    /// The bare address a message of ours went to. Servers (Prosody) strip `to` from a message a client sends to its own
    /// bare address, so such a note reaches us, and sits in the archive, without a recipient.
    private func recipient(of message: InboundMessage, origin: MessageOrigin) -> JID? {
        if let to = message.to?.bare { return to }
        if case .carbonSent = origin { return nil }
        return message.from?.bare == me ? me : nil
    }

    /// Who sent the message, or `nil` if the combination of origin and addresses is inconsistent (forged carbon).
    private func direction(of message: InboundMessage, origin: MessageOrigin) -> MessageDirection? {
        let fromMe = message.from?.bare == me
        switch origin {
        case .carbonSent: return fromMe ? .outgoing : nil
        case .carbonReceived:
            // A note to ourselves is "received" by our other devices too, and it is ours.
            return fromMe ? (recipient(of: message, origin: origin) == me ? .outgoing : nil) : .incoming
        case .live, .archive: return fromMe ? .outgoing : .incoming
        }
    }

    private func acknowledgement(
        for message: InboundMessage, peer: JID, direction: MessageDirection, origin: MessageOrigin
    ) -> Acknowledgement? {
        guard direction == .incoming, let id = message.id, !id.isEmpty else { return nil }
        switch origin {
        case .live: break
        // Messages that arrived while we were away were never acknowledged. Whether they really are new
        // is decided by whoever stores them; a copy of a message another device received is that device's to answer.
        case .archive(_, _, let isCatchUp) where isCatchUp: break
        default: return nil
        }
        if message.receiptRequested {
            return Acknowledgement(kind: .deliveryReceipt, peer: peer.bareString, stanzaId: id)
        }
        if message.isMarkable {
            return Acknowledgement(kind: .chatMarker, peer: peer.bareString, stanzaId: id)
        }
        return nil
    }
}

/// Who is typing right now. Indications that are never cancelled (a contact that lost connection) expire.
public struct TypingTracker: Sendable, Equatable {
    public let timeout: TimeInterval
    private var composingSince: [String: Date] = [:]

    public init(timeout: TimeInterval = 30) {
        self.timeout = timeout
    }

    public var typing: Set<String> { Set(composingSince.keys) }

    /// The time at which the oldest indication expires, to schedule the next `expire`.
    public var nextExpiry: Date? { composingSince.values.min().map { $0.addingTimeInterval(timeout) } }

    /// Returns whether the set of people typing changed.
    @discardableResult
    public mutating func apply(_ state: ChatStateKind, peer: String, at date: Date) -> Bool {
        if state == .composing {
            let isNew = composingSince[peer] == nil
            composingSince[peer] = date
            return isNew
        }
        return composingSince.removeValue(forKey: peer) != nil
    }

    @discardableResult
    public mutating func expire(at date: Date) -> Bool {
        let before = composingSince.count
        composingSince = composingSince.filter { date.timeIntervalSince($0.value) < timeout }
        return composingSince.count != before
    }

    public mutating func removeAll() {
        composingSince.removeAll()
    }
}
