import Foundation
import Martin
import MintzoCore

public enum ContactError: LocalizedError {
    case invalidAddress
    case blockingUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidAddress: return "This is not a valid XMPP address."
        case .blockingUnavailable: return "This server doesn't support blocking."
        }
    }
}

/// Why a reaction could not be sent.
public enum ReactionError: Error, Sendable {
    case offline
    /// The reaction is for a message in a group we are not in right now.
    case notInGroup
}

// Messaging and contact management for the UI.
extension XMPPAccountSession {
    // MARK: Messaging

    /// Bare addresses of contacts that are typing right now.
    public var typingJids: Set<String> { transport.typingJids }

    public var privacy: ChatPrivacy {
        get { transport.privacy }
        set { transport.privacy = newValue }
    }

    /// Called for each message that arrives live and is unread, to show a notification.
    public var onIncomingMessage: (@MainActor (IncomingNotice) -> Void)? {
        get { transport.onIncomingMessage }
        set { transport.onIncomingMessage = newValue }
    }

    /// Called for each incoming message that arrives live and is stored, before the decision to show an alert.
    public var onLiveMessageStored: (@MainActor () -> Void)? {
        get { transport.onLiveMessageStored }
        set { transport.onLiveMessageStored = newValue }
    }

    /// Sends the messages the user wrote while offline, plus the one just queued.
    public func sendQueuedMessages() {
        transport.flushOutbox()
    }

    /// Marks a conversation as read and, if the user allows it, lets the sender know.
    public func markRead(conversationId: Int64) async throws {
        try await transport.markRead(conversationId: conversationId)
    }

    public func setComposing(_ composing: Bool, with jid: String) {
        transport.setComposing(composing, with: jid)
    }

    /// Fetches a page of older messages from the server archive. Returns whether there may be more.
    public func loadEarlierMessages(with jid: String) async -> Bool {
        await transport.loadEarlier(with: jid)
    }

    /// Brings the server archive of a one-to-one chat up to date; done when the chat is opened.
    public func syncChatArchive(with jid: String) async {
        await transport.syncConversation(with: jid)
    }

    /// Sends the full set of reactions we have on a message (XEP-0444); an empty set takes them back.
    /// `targetId` is the message's id in a chat and the id the room gave it (`stanza-id`) in a group.
    public func sendReactions(_ emojis: [String], toMessage targetId: String, in conversation: String, kind: ConversationKind) async throws {
        try await transport.sendReactions(emojis, toMessage: targetId, in: conversation, kind: kind)
    }

    /// Fetches a file a contact shared and keeps it on this device, decrypted. The attachment then has a `localPath`.
    /// `maxBytes` caps the size accepted (100 MB at most). Throws `FileDownloadError`.
    public func downloadAttachment(_ attachment: Attachment, maxBytes: Int64? = nil) async throws {
        try await transport.downloadAttachment(attachment, maxBytes: maxBytes ?? FileTransfer.maxBytes)
    }

    // MARK: Contacts

    /// Adds the address to the roster and asks to see its presence (RFC 6121).
    public func addContact(jid: String, name: String?) async throws {
        let target = try Self.address(jid)
        _ = try await client.module(.roster).addItem(jid: target, name: name, groups: [])
        try await client.module(.presence).subscribe(to: target)
    }

    /// Lets the person see our presence, and asks to see theirs too, so both sides get receipts and typing.
    public func acceptSubscriptionRequest(from jid: String) async throws {
        let target = try Self.address(jid)
        try await client.module(.presence).subscribed(by: target)
        subscriptionRequests.removeAll { $0 == jid }
        let existing = try await store.contact(accountId: accountId, jid: jid)
        if existing == nil {
            _ = try await client.module(.roster).addItem(jid: target, name: nil, groups: [])
        }
        if existing?.subscription.receivesPresence != true {
            try await client.module(.presence).subscribe(to: target)
        }
    }

    public func declineSubscriptionRequest(from jid: String) async throws {
        let target = try Self.address(jid)
        subscriptionRequests.removeAll { $0 == jid }
        try await client.module(.presence).unsubscribed(by: target)
    }

    /// Removes the contact from the roster; the server also cancels both subscriptions.
    public func removeContact(jid: String) async throws {
        _ = try await client.module(.roster).removeItem(jid: try Self.address(jid))
    }

    /// Names the contact in our roster, which the server shares with our other devices. A blank name goes back to
    /// the one they publish. Their groups are kept.
    public func setContactName(jid: String, name: String?) async throws {
        let target = try Self.address(jid)
        guard let contact = try await store.contact(accountId: accountId, jid: jid) else { throw AccountFailure.invalidInput }
        let chosen = PeerName.sanitize(name, jid: jid)
        do {
            _ = try await client.module(.roster).updateItem(jid: target, name: chosen, groups: contact.groups)
        } catch {
            throw AccountFailure.from(error)
        }
        if chosen == nil { await peerNames.refresh(jid) }
    }

    /// The name the person publishes for themselves (nickname, then card), asked of their server now.
    public func publishedName(of jid: String) async -> String? {
        await peerNames.refresh(jid)
    }

    // MARK: Blocking (XEP-0191)

    /// Asks the server to stop delivering anything from `jid` (an address or a domain). Contacts are not told.
    public func block(jid: String) async throws {
        let module = client.module(.blockingCommand)
        guard module.isAvailable else { throw ContactError.blockingUnavailable }
        try await module.block(jids: [try Self.address(jid)])
    }

    /// Lifts a block. `jid` is an entry of `blockedJids`, so it is not reduced to a bare address.
    public func unblock(jid: String) async throws {
        let module = client.module(.blockingCommand)
        guard module.isAvailable else { throw ContactError.blockingUnavailable }
        try await module.unblock(jids: [Martin.JID(jid)])
    }

    func receivedSubscriptionRequest(from jid: String) {
        Task { [weak self] in
            guard let self else { return }
            // We asked to see them first, so this is the other half of the same wish.
            if let contact = try? await store.contact(accountId: accountId, jid: jid),
                contact.ask || contact.subscription.receivesPresence {
                do {
                    try await client.module(.presence).subscribed(by: Martin.JID(jid))
                } catch {
                    record("Could not accept a contact's request to see us: \(error.localizedDescription)")
                }
                return
            }
            if !subscriptionRequests.contains(jid) { subscriptionRequests.append(jid) }
        }
    }

    // MARK: Profile picture

    /// The most a published picture may weigh.
    public static let maxAvatarBytes = AvatarService.maxPublishedBytes

    /// Publishes a PNG as our picture (XEP-0084); contacts see it as soon as their clients fetch it. Throws `AvatarPublishError`.
    public func publishAvatar(png: Data, width: Int, height: Int) async throws {
        try await avatars.publish(png: png, width: width, height: height)
    }

    /// Takes our picture down. Throws `AvatarPublishError`.
    public func removeAvatar() async throws {
        try await avatars.removeOwnPicture()
    }

    private static func address(_ string: String) throws -> Martin.JID {
        guard let jid = MintzoCore.JID(string) else { throw ContactError.invalidAddress }
        return Martin.JID(jid.bareString)
    }
}
