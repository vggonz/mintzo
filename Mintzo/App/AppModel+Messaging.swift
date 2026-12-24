import Foundation
import MintzoCore
import MintzoXMPP

// Sending, editing, deleting and reacting to messages. Queued messages are handed to the session once stored; the
// order of the sends in one conversation is kept by the lanes in `AppModel`.
extension AppModel {
    // MARK: Messaging

    /// Messages of any conversation containing every word typed (the last as a prefix), newest first.
    func searchMessages(_ text: String) async -> [Message] {
        (try? await store.search(accountId: accountId, text: text, limit: 40)) ?? []
    }

    func send(_ text: String, to conversation: Conversation, replyingTo reply: MessageRow? = nil) async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let conversationId = conversation.id else { return }
        let stanzaId = UUID().uuidString
        let answered = reply.flatMap { replyDetails(for: $0, in: conversation) }
        await sendOutgoing(to: conversation, conversationId: conversationId, stanzaId: stanzaId) { encrypted in
            _ = try await store.queueOutgoing(
                accountId: accountId, conversationJid: conversation.jid, kind: conversation.kind, myJid: myJid,
                stanzaId: stanzaId, body: body, replyToStanzaId: answered?.id, replyToJid: answered?.author,
                replyQuote: answered?.quote, isEncrypted: encrypted)
        }
    }

    /// Queues one outgoing message and, once that worked, hands it on: to the session, or to the demo's pretend
    /// delivery. A message that could not be queued goes no further.
    private func sendOutgoing(
        to conversation: Conversation, conversationId: Int64, stanzaId: String,
        queue: (_ encrypted: Bool) async throws -> Void
    ) async {
        // One message at a time per conversation: working out whether to encrypt can take a while, and a message sent
        // later must not be queued before an earlier one.
        await enterSendLane(conversationId)
        let encrypted = await shouldEncrypt(conversation)
        let queued = await perform { try await queue(encrypted) }
        leaveSendLane(conversationId)
        guard queued else { return }
        if let session {
            session.sendQueuedMessages()
            donateSuggestion(for: conversation)
        } else {
            await simulateDelivery(conversationId: conversationId, stanzaId: stanzaId)
        }
    }

    /// The conversations the user writes to, people and groups, are offered as targets in the share sheet.
    private func donateSuggestion(for conversation: Conversation) {
        if conversation.kind == .groupchat {
            ConversationDonor.donate(
                jid: conversation.jid, title: conversation.displayTitle, avatarFile: avatars.fileURL(for: conversation.jid),
                isGroup: true)
            return
        }
        let title = isSelf(conversation.jid) ? String(localized: "Notes to yourself") : displayName(for: conversation.jid)
        ConversationDonor.donate(jid: conversation.jid, title: title, avatarFile: avatars.fileURL(for: conversation.jid))
    }

    /// How a message is named in a quote of it: by nickname in a group, by name in a chat.
    func authorName(of row: MessageRow, in conversation: Conversation) -> String {
        if row.message.direction == .outgoing {
            if conversation.kind == .groupchat { return roomInfo(for: conversation.jid)?.nickname ?? myJid }
            return ownName ?? myJid
        }
        if conversation.kind == .groupchat { return row.message.senderNick ?? row.message.senderJid }
        return displayName(for: conversation.jid)
    }

    /// What a reply to the message needs (XEP-0461): the id the other side knows it by, its author as the reply
    /// names them, and the quote for clients that do not know replies (XEP-0428).
    private func replyDetails(for row: MessageRow, in conversation: Conversation) -> (id: String, author: String?, quote: String)? {
        let isGroup = conversation.kind == .groupchat
        guard let id = row.replyId(inGroup: isGroup) else { return nil }
        let author: String?
        if isGroup {
            let nick = row.message.direction == .outgoing ? roomInfo(for: conversation.jid)?.nickname : row.message.senderNick
            author = nick.map { "\(conversation.jid)/\($0)" }
        } else {
            author = row.message.direction == .outgoing ? myJid : conversation.jid
        }
        let quote = ReplyFallback.quote(author: authorName(of: row, in: conversation), text: row.quotableText)
        return (id, author, quote)
    }

    /// Queues a file (already inside the attachments directory) for upload and sending.
    func send(_ file: PickedFile, to conversation: Conversation) async {
        guard let conversationId = conversation.id else {
            attachments.files.remove(file.localPath)
            return
        }
        let stanzaId = UUID().uuidString
        let draft = file.draft
        await sendOutgoing(to: conversation, conversationId: conversationId, stanzaId: stanzaId) { encrypted in
            _ = try await store.queueOutgoing(
                accountId: accountId, conversationJid: conversation.jid, kind: conversation.kind, myJid: myJid,
                stanzaId: stanzaId, body: "", isEncrypted: encrypted, attachments: [draft])
        }
    }

    /// Unknown (offline, slow server) counts as encrypted: a message must not go out in the clear by accident.
    private func shouldEncrypt(_ conversation: Conversation) async -> Bool {
        let usesByDefault = Preferences.usesOMEMOByDefault
        let needsPeer = EncryptionPolicy.needsPeerStatus(
            supportsOMEMO: supportsEncryption, omemoEnabled: conversation.omemoEnabled,
            omemoPinned: conversation.omemoPinned, usesByDefault: usesByDefault)
        let peer = needsPeer ? await resolveEncryption(for: conversation) : nil
        return EncryptionPolicy.shouldEncrypt(
            supportsOMEMO: supportsEncryption, omemoEnabled: conversation.omemoEnabled,
            omemoPinned: conversation.omemoPinned, usesByDefault: usesByDefault, peer: peer)
    }

    /// Queues a failed message again. `unencrypted` is the user's explicit choice to send it without OMEMO.
    func retry(_ message: Message, in conversation: Conversation, unencrypted: Bool = false) async {
        guard let conversationId = conversation.id else { return }
        await perform {
            if try await store.retryFailed(conversationId: conversationId, stanzaId: message.stanzaId, unencrypted: unencrypted) {
                session?.sendQueuedMessages()
            }
        }
    }

    /// Fetches older messages from the server archive. Returns whether there may be more.
    func loadEarlierMessages(jid: String) async -> Bool {
        await session?.loadEarlierMessages(with: jid) ?? false
    }

    /// Brings the archive of a chat that has just been opened up to date.
    func syncChatArchive(jid: String) async {
        await session?.syncChatArchive(with: jid)
    }

    // MARK: Editing, deleting and moderating

    /// Changes the text of a message we sent and tells the other side (XEP-0308).
    func edit(messageId: Int64, text: String) async {
        do {
            try await store.editOutgoing(messageId: messageId, body: text)
        } catch MessageActionError.emptyBody {
            return
        } catch MessageActionError.notAllowed {
            errorMessage = String(localized: "This message can't be edited.")
            return
        } catch {
            present(error)
            return
        }
        session?.sendQueuedMessages()
    }

    /// Takes back a message we sent (XEP-0424). Its text is removed here at once and the files it carried are deleted.
    func retract(_ row: MessageRow) async {
        guard let id = row.message.id else { return }
        await perform {
            let files = try await store.retractOutgoing(messageId: id)
            for name in files { attachments.files.remove(name) }
        }
        session?.sendQueuedMessages()
    }

    /// Whether we are a moderator of the group and the room can take somebody else's message down for everyone.
    func canModerate(_ row: MessageRow, in conversation: Conversation) -> Bool {
        guard conversation.kind == .groupchat, row.message.direction == .incoming, !row.message.isRetracted,
            row.message.serverId != nil
        else { return false }
        return roomInfo(for: conversation.jid)?.canModerate ?? false
    }

    /// Takes down somebody else's message for everyone in the group (XEP-0425). The room's notice replaces the text.
    func moderate(_ row: MessageRow, in conversation: Conversation) async {
        guard let rooms, let serverId = row.message.serverId else { return }
        do {
            try await rooms.moderate(serverId: serverId, in: conversation.jid, reason: nil)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = groupErrorText(error)
        }
    }

    func setComposing(_ composing: Bool, with jid: String) {
        session?.setComposing(composing, with: jid)
    }

    /// Toggles one of my reactions on a message, sending the full updated set (XEP-0444 semantics).
    func toggleReaction(_ emoji: String, on row: MessageRow, in conversation: Conversation) async {
        guard let conversationId = conversation.id else { return }
        var emojis = row.reactions.filter(\.reactedByMe).map(\.emoji)
        if let index = emojis.firstIndex(of: emoji) {
            emojis.remove(at: index)
        } else {
            emojis.append(emoji)
        }
        let target: ReactionTarget
        if conversation.kind == .groupchat {
            guard let serverId = row.message.serverId else { return }
            target = .serverId(serverId)
        } else {
            target = .stanzaId(row.message.stanzaId)
        }
        if let session {
            // Sent first, so the screen never shows a reaction the other side did not get.
            let targetId: String
            switch target {
            case .serverId(let id), .stanzaId(let id): targetId = id
            }
            do {
                try await session.sendReactions(emojis, toMessage: targetId, in: conversation.jid, kind: conversation.kind)
            } catch let error as ReactionError {
                errorMessage = switch error {
                case .offline: String(localized: "You're offline.")
                case .notInGroup: String(localized: "You're not in this group right now.")
                }
                return
            } catch {
                present(error)
                return
            }
        }
        await perform {
            _ = try await store.applyReactions(
                conversationId: conversationId, target: target, senderKey: myJid, emojis: emojis, at: Date())
        }
    }

    /// Whether the other side can know the message: queued or failed messages and unarchived room messages cannot be reacted to.
    func canReact(to row: MessageRow, in conversation: Conversation) -> Bool {
        if row.message.isRetracted { return false }
        if isDemo { return true }
        if conversation.kind == .groupchat, row.message.serverId == nil { return false }
        if row.message.direction == .outgoing { return row.message.status != .pending && row.message.status != .failed }
        return true
    }

    private func simulateDelivery(conversationId: Int64, stanzaId: String) async {
        for status in [MessageStatus.sent, .delivered, .displayed] {
            try? await Task.sleep(for: .milliseconds(700))
            _ = try? await store.updateStatus(conversationId: conversationId, stanzaId: stanzaId, to: status)
        }
    }
}
