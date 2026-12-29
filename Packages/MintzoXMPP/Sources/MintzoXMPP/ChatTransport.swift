import Combine
import Foundation
import Martin
import MintzoCore
import Observation

/// What the user lets the app tell contacts about their activity.
public struct ChatPrivacy: Sendable, Equatable {
    /// Tell the sender that their messages were read (XEP-0333 `displayed`).
    public var sendsReadMarkers: Bool
    /// Tell the contact that we are typing (XEP-0085).
    public var sendsTypingState: Bool

    public init(sendsReadMarkers: Bool = true, sendsTypingState: Bool = true) {
        self.sendsReadMarkers = sendsReadMarkers
        self.sendsTypingState = sendsTypingState
    }
}

/// A message that just arrived live, for notifications. It may also be someone's reaction to a message of ours.
public struct IncomingNotice: Sendable, Equatable {
    public var conversationJid: String
    public var body: String
    /// Encrypted content that could not be read, so there is no text to show.
    public var isUnreadable: Bool
    /// Who wrote it, for messages in a room.
    public var senderNick: String?
    /// What the message carries when it is a file; `body` is then only the caption, if any.
    public var attachmentKind: AttachmentKind?
    /// What makes the message worth an alert besides being new.
    public var traits = NoticeTraits()
    /// The emojis somebody added to a message of ours. `body` and `attachmentKind` then describe that message.
    public var reactedEmojis: [String] = []

    /// Whether the kinds of alert switched on let this one through.
    public func isAllowed(by kinds: NotificationKinds) -> Bool {
        reactedEmojis.isEmpty ? kinds.alerts(forMessageWith: traits) : kinds.contains(.reactions)
    }

    /// What the alert says.
    public func notificationBody(showsPreview: Bool) -> NotificationBody {
        if reactedEmojis.isEmpty {
            return NotificationBody(
                text: body, isUnreadable: isUnreadable, attachmentKind: attachmentKind, showsPreview: showsPreview)
        }
        return NotificationBody(
            reactions: reactedEmojis, toText: body, attachmentKind: attachmentKind, showsPreview: showsPreview)
    }
}

/// Work for the inbound pipeline. Everything goes through one queue so database writes keep the order of the stream.
private enum PipelineItem: Sendable {
    case stanza(InboundMessage, MessageOrigin)
    case setAnchor(String)
    case roomConfigurationChanged(String)
}

/// The archive queries in flight, with what to expect from each; read from Martin's queue.
private final class QueryRegistry: @unchecked Sendable {
    struct Entry {
        /// The messages are news (we were away) rather than old history.
        var isCatchUp: Bool
        /// The only entity whose results are accepted: our own account or the room that was asked.
        var source: String
        /// How many results have come in so far.
        var received = 0
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func register(_ id: String, source: String, isCatchUp: Bool) {
        lock.withLock { entries[id] = Entry(isCatchUp: isCatchUp, source: source.lowercased()) }
    }

    func entry(_ id: String) -> Entry? {
        lock.withLock { entries[id] }
    }

    func noteResult(_ id: String) {
        lock.withLock { entries[id]?.received += 1 }
    }

    /// Forgets the query and says how many results it brought.
    @discardableResult
    func remove(_ id: String) -> Int {
        lock.withLock { entries.removeValue(forKey: id)?.received ?? 0 }
    }
}

/// Messaging of an account, one-to-one and in rooms: stores what arrives, sends what the user wrote, and keeps both
/// sides informed (receipts, read markers, typing). Also keeps the local history in step with the server archives.
@MainActor
@Observable
final class ChatTransport {
    /// Bare addresses of contacts that are typing right now.
    private(set) var typingJids: Set<String> = []
    var privacy = ChatPrivacy()
    @ObservationIgnored var onIncomingMessage: (@MainActor (IncomingNotice) -> Void)?
    /// An incoming message (or the correction of one) arrived live and was stored, whether or not it is worth an alert.
    /// Called once its alert, if any, has been posted.
    @ObservationIgnored var onLiveMessageStored: (@MainActor () -> Void)?
    /// Who should be able to read an encrypted message to a group (their bare addresses). Set once rooms exist.
    @ObservationIgnored var groupRecipients: (@MainActor (String) async throws -> [String])?
    /// Reports the members an encrypted group message could not be written for (empty when everyone is covered).
    @ObservationIgnored var groupEncryptionGaps: (@MainActor (String, [String]) -> Void)?
    /// Call messages found in the account archive, for what became of a call while the app was away.
    @ObservationIgnored var onArchivedCallSignal: (@MainActor (CallSignal, MintzoCore.JID) -> Void)?
    /// A room we are in said its configuration changed (its address).
    @ObservationIgnored var onRoomConfigurationChanged: (@MainActor (String) -> Void)?

    let messageModule: MintzoMessageModule

    @ObservationIgnored private let accountId: Int64
    @ObservationIgnored private let store: MintzoCore.ChatStore
    @ObservationIgnored private let client: XMPPClient
    @ObservationIgnored private let omemo: OMEMOService?
    @ObservationIgnored private let transfer: FileTransfer
    @ObservationIgnored private var uploadAttempts: [String: Int] = [:]
    /// When each queued message first failed to go out for reasons of its own, by stanza id.
    @ObservationIgnored private var sendFailingSince: [String: Date] = [:]
    @ObservationIgnored private let interpreter: MessageInterpreter
    @ObservationIgnored var log: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored private let pipeline: AsyncStream<PipelineItem>.Continuation
    @ObservationIgnored private let queries = QueryRegistry()
    @ObservationIgnored private var pipelineTask: Task<Void, Never>?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var flushRetryTask: Task<Void, Never>?
    @ObservationIgnored private var flushRetryDue: Date?
    /// Held for a whole pass over the outbox: the share extension sends queued messages too, and a message must go out
    /// once. `nil` when there is no extension.
    @ObservationIgnored private let outboxLock: ProcessLock?
    @ObservationIgnored private var tracker = TypingTracker()
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var lastSentState: [String: ChatStateKind] = [:]
    @ObservationIgnored private var isFlushing = false
    @ObservationIgnored private var flushRequested = false
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var needsArchiveSync = false
    @ObservationIgnored private var archiveRetryTask: Task<Void, Never>?
    @ObservationIgnored private var archiveRetries = 0
    @ObservationIgnored private var loadingEarlier: Set<String> = []
    @ObservationIgnored private var archiveReaders = 0
    /// Our nickname in each room we are in or are joining, by room address. Messages from other rooms are dropped.
    @ObservationIgnored private var roomNicknames: [String: String] = [:]
    @ObservationIgnored private var roomNicknamesLoaded = false
    @ObservationIgnored private var joinedRooms: Set<String> = []
    /// The archive protocol of each room that keeps one.
    @ObservationIgnored private var roomArchives: [String: MessageArchiveManagementModule.Version] = [:]
    @ObservationIgnored private var syncingRooms: Set<String> = []
    @ObservationIgnored private var syncingChats: Set<String> = []
    /// When each chat was last asked about, to not ask again and again.
    @ObservationIgnored private var chatSyncs: [String: Date] = [:]
    /// When each chat's archive was last read to the end.
    @ObservationIgnored private var chatsSynced: [String: Date] = [:]
    @ObservationIgnored private var sessionStartedAt: Date?
    @ObservationIgnored private var accountArchiveSource = ""
    @ObservationIgnored private let ownJid: String
    /// Notes to ourselves written to the stream and not yet seen coming back, by stanza id. The server hands such a
    /// message to every resource of the account, this one included, so that is the only sign it has the note.
    @ObservationIgnored private var unechoedNotes: [String: Date] = [:]
    /// How long a note to ourselves is waited for. A server that does not echo it must not make the app write it again.
    private static let noteEchoWindow: TimeInterval = 20

    init(
        accountId: Int64, me: MintzoCore.JID, store: MintzoCore.ChatStore, client: XMPPClient, omemo: OMEMOService?,
        transfer: FileTransfer, outboxLock: ProcessLock? = nil
    ) {
        self.accountId = accountId
        self.store = store
        self.client = client
        self.omemo = omemo
        self.transfer = transfer
        self.outboxLock = outboxLock
        self.ownJid = me.bareString
        self.interpreter = MessageInterpreter(accountId: accountId, me: me)

        let (stream, continuation) = AsyncStream<PipelineItem>.makeStream()
        self.pipeline = continuation
        self.messageModule = MintzoMessageModule(
            omemo: omemo, onRoomConfigurationChanged: { continuation.yield(.roomConfigurationChanged($0)) },
            onInbound: { message, origin in continuation.yield(.stanza(message, origin)) })

        pipelineTask = Task { [weak self] in
            for await item in stream {
                guard let self else { return }
                await self.handle(item)
            }
        }
        observeArchive(me: me.bareString)
    }

    func stop() {
        pipeline.finish()
        pipelineTask?.cancel()
        expiryTask?.cancel()
        flushRetryTask?.cancel()
        archiveRetryTask?.cancel()
        cancellables.removeAll()
    }

    private var isConnected: Bool {
        if case .connected = client.state { return true }
        return false
    }

    // MARK: Stream lifecycle

    func streamStarted(resumed: Bool) {
        if !resumed {
            // A new session leaves every room; they are joined again after this.
            joinedRooms.removeAll()
            lastSentState.removeAll()
            needsArchiveSync = true
            archiveRetries = 0
            sessionStartedAt = Date()
            chatsSynced.removeAll()
            Task { [weak self] in await self?.enableCarbons() }
        }
        flushOutbox()
        startArchiveSyncIfReady()
    }

    func streamEnded() {
        tracker.removeAll()
        typingJids = []
        expiryTask?.cancel()
        archiveRetryTask?.cancel()
        // A failure streak must not span a lost connection, or the first failure after it could give the message up.
        sendFailingSince.removeAll()
        transfer.connectionLost()
        // A note written to a stream that went away before it came back may never have reached the server: it is
        // written again (same ids, so whoever has it already drops the copy) once the stream is back.
        let lost = Array(unechoedNotes.keys)
        unechoedNotes.removeAll()
        if !lost.isEmpty { Task { [weak self] in await self?.requeueNotes(lost) } }
    }

    private func requeueNotes(_ stanzaIds: [String]) async {
        do {
            let queued = try await store.requeueUnconfirmed(accountId: accountId, stanzaIds: stanzaIds)
            log("The stream ended before \(stanzaIds.count) note(s) to ourselves came back; \(queued) queued again")
            if queued > 0, isConnected { flushOutbox() }
        } catch {
            log("Could not queue the notes to ourselves again: \(error.localizedDescription)")
        }
    }

    private func noteWritten(_ item: OutgoingItem) {
        let id = item.message.stanzaId
        unechoedNotes[id] = Date()
        log(
            "Note to ourselves written (\(item.message.isEncrypted ? "encrypted" : "not encrypted"), "
                + "\(item.attachments.isEmpty ? "text" : "file"))")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.noteEchoWindow))
            self?.noteEchoOverdue(id)
        }
    }

    private func noteEchoOverdue(_ id: String) {
        // A note written again after a lost stream has a wait of its own.
        guard let writtenAt = unechoedNotes[id], Date().timeIntervalSince(writtenAt) >= Self.noteEchoWindow - 1 else { return }
        unechoedNotes[id] = nil
        log("A note to ourselves did not come back from the server within \(Int(Self.noteEchoWindow)) s")
    }

    /// Looks for the note we wrote in what the server sent: its copy to this resource, or the archive.
    private func noteCameBack(_ message: InboundMessage, origin: MessageOrigin) {
        // The server may have stripped the recipient of a note to our own bare address.
        guard !unechoedNotes.isEmpty, message.from?.bare.bareString == ownJid,
            message.to == nil || message.to?.bare.bareString == ownJid,
            let id = [message.originId, message.id].compactMap({ $0 }).first(where: { unechoedNotes[$0] != nil }),
            let writtenAt = unechoedNotes.removeValue(forKey: id)
        else { return }
        let hasId: Bool
        let source: String
        switch origin {
        case .live:
            source = "live"
            hasId = message.stanzaIds[ownJid] != nil
        case .carbonReceived, .carbonSent:
            source = "as a carbon copy"
            hasId = message.stanzaIds[ownJid] != nil
        case .archive:
            source = "from the archive"
            hasId = true
        }
        log(
            "A note to ourselves came back \(source) after "
                + "\(String(format: "%.1f", Date().timeIntervalSince(writtenAt))) s; the server gave it "
                + "\(hasId ? "an archive id" : "no archive id")")
    }

    // MARK: Rooms

    /// Records our nickname in a room. Must happen before the join request goes out, so that the history and the
    /// reflection of our own messages are recognised as ours.
    func setRoomNickname(_ nickname: String, for room: String) {
        roomNicknames[room] = nickname
    }

    func roomNickname(of room: String) -> String? {
        roomNicknames[room]
    }

    /// The room accepted us: queued messages go out and its archive is read.
    func roomJoined(_ room: String, archive: MessageArchiveManagementModule.Version?) {
        joinedRooms.insert(room)
        roomArchives[room] = archive
        flushOutbox()
        Task { [weak self] in await self?.syncRoomArchive(room) }
    }

    /// We are no longer in the room, but it stays known; its messages wait in the outbox.
    func roomLeft(_ room: String) {
        joinedRooms.remove(room)
    }

    /// Forgets a room altogether.
    func removeRoom(_ room: String) {
        joinedRooms.remove(room)
        roomNicknames[room] = nil
        roomArchives[room] = nil
    }

    private func enableCarbons() async {
        do {
            try await messageModule.enableCarbons()
        } catch {
            log("Message carbons could not be enabled: \(error.localizedDescription)")
        }
    }

    // MARK: Inbound

    private func handle(_ item: PipelineItem) async {
        switch item {
        case .setAnchor(let id):
            do {
                try await store.setArchiveAnchor(accountId: accountId, id: id)
            } catch {
                log("Could not save the archive position: \(error.localizedDescription)")
            }
        case .roomConfigurationChanged(let room):
            // Anyone can claim to be a room; only those we joined are believed.
            if await knownRoomNicknames()[room] != nil { onRoomConfigurationChanged?(room) }
        case .stanza(let message, let origin):
            noteCameBack(message, origin: origin)
            if let signal = message.callSignal, let from = message.from, message.type != "groupchat", case .archive = origin {
                onArchivedCallSignal?(signal, from)
            }
            var nicknames: [String: String] = [:]
            if message.type == "groupchat" {
                // Anyone can claim to be a room; only those we joined are believed.
                nicknames = await knownRoomNicknames()
                guard let room = message.from?.bare.bareString, nicknames[room] != nil else { return }
            }
            for event in interpreter.interpret(message, origin: origin, roomNicknames: nicknames) {
                await apply(event, origin: origin)
            }
        }
    }

    private func knownRoomNicknames() async -> [String: String] {
        // Without them a room's message is not believed, so it would be dropped: wait for a suspended database.
        while !roomNicknamesLoaded, !Task.isCancelled {
            do {
                let stored = try await store.roomNicknames(accountId: accountId)
                roomNicknames.merge(stored) { current, _ in current }
                roomNicknamesLoaded = true
            } catch where MintzoDatabase.isSuspension(error) {
                try? await Task.sleep(for: .seconds(1))
            } catch {
                log("Could not read the rooms: \(error.localizedDescription)")
                break
            }
        }
        return roomNicknames
    }

    /// A message that arrives while the database is suspended (the app is in the background) waits for it instead of
    /// being lost: the account archive position moves with archive pages only, and a stream that was resumed has
    /// acknowledged the message already, so nothing would bring it back until the next new stream. Everything behind it
    /// waits too, which keeps the order of the stream.
    private func apply(_ event: InboundEvent, origin: MessageOrigin) async {
        while !Task.isCancelled {
            do {
                try await applyOnce(event, origin: origin)
                return
            } catch {
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Throws only when the database is suspended; every other failure is logged.
    private func applyOnce(_ event: InboundEvent, origin: MessageOrigin) async throws {
        do {
            switch event {
            case .message(let incoming, let acknowledgement):
                let result = try await store.ingest(incoming)
                var isNew = false
                if case .inserted = result { isNew = true }
                var stored = false
                if origin == .live, incoming.direction == .incoming {
                    switch result {
                    case .inserted, .corrected: stored = true
                    case .merged, .duplicate: break
                    }
                }
                // Catch-up copies are acknowledged only once, when they are new; live ones always, as the sender may be retrying.
                if let acknowledgement, isNew || origin == .live { await acknowledge(acknowledgement) }
                // The history a room replays on joining arrives as live messages, but is not news.
                let isFresh = incoming.kind != .groupchat || abs(incoming.sentAt.timeIntervalSinceNow) < 120
                if isNew, origin == .live, incoming.countsAsUnread, isFresh {
                    // Failing to tell what the message is must not lose its alert.
                    let traits = (try? await store.noticeTraits(
                        of: incoming, ownNickname: roomNicknames[incoming.conversationJid])) ?? NoticeTraits()
                    onIncomingMessage?(IncomingNotice(
                        conversationJid: incoming.conversationJid, body: incoming.body, isUnreadable: incoming.decryptionFailed,
                        senderNick: incoming.senderNick,
                        attachmentKind: incoming.attachments.first.map {
                            AttachmentKind(mimeType: $0.mimeType, fileName: $0.fileName)
                        },
                        traits: traits))
                }
                // After the alert, in the same turn: the extension takes this as "the app has alerted it".
                if stored { onLiveMessageStored?() }
            case .roomSubject(let room, let subject):
                try await store.setRoomSubject(accountId: accountId, jid: room, subject)
            case .invitation(let invitation):
                try await store.saveInvitation(invitation)
            case .reactions(let jid, let target, let sender, let emojis, let date, let nick):
                let update = try await store.applyIncomingReactions(
                    accountId: accountId, conversationJid: jid, target: target, senderKey: sender, emojis: emojis, at: date)
                // Ours come back from another device, and what arrives from the archive is not news.
                guard origin == .live, sender != interpreter.me.bareString else { break }
                if let own = update.ownMessage, !update.added.isEmpty {
                    onIncomingMessage?(IncomingNotice(
                        conversationJid: jid, body: own.body, isUnreadable: false, senderNick: nick,
                        attachmentKind: own.attachmentKind, reactedEmojis: update.added))
                }
                if update.changed { onLiveMessageStored?() }
            case .retraction(let jid, let target, let sender):
                let result = try await store.applyRetraction(
                    accountId: accountId, conversationJid: jid, targetId: target, senderJid: sender)
                if case .retracted(_, let files) = result { transfer.removeFiles(files) }
            case .delivered(let jid, let id):
                try await store.applyDeliveryStatus(accountId: accountId, conversationJid: jid, stanzaId: id, status: .delivered)
            case .displayed(let jid, let id):
                try await store.applyDeliveryStatus(accountId: accountId, conversationJid: jid, stanzaId: id, status: .displayed)
            case .failed(let jid, let id):
                try await store.applyDeliveryStatus(accountId: accountId, conversationJid: jid, stanzaId: id, status: .failed)
            case .chatState(let peer, let state):
                if tracker.apply(state, peer: peer, at: Date()) { typingJids = tracker.typing }
                scheduleTypingExpiry()
            }
        } catch where MintzoDatabase.isSuspension(error) {
            throw error
        } catch {
            log("Could not process a message: \(error.localizedDescription)")
        }
    }

    private func scheduleTypingExpiry() {
        expiryTask?.cancel()
        guard let next = tracker.nextExpiry else { return }
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.1, next.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            if self.tracker.expire(at: Date()) { self.typingJids = self.tracker.typing }
            self.scheduleTypingExpiry()
        }
    }

    // MARK: Acknowledgements

    /// Receipts, markers and typing go only to contacts who may see our presence; anyone else could use them to probe us.
    private func contactCanSeeUs(_ peer: String) async -> Bool {
        do {
            guard let contact = try await store.contact(accountId: accountId, jid: peer) else { return false }
            return contact.subscription == .from || contact.subscription == .both
        } catch {
            log("Could not read a contact: \(error.localizedDescription)")
            return false
        }
    }

    private func acknowledge(_ acknowledgement: Acknowledgement) async {
        guard isConnected, await contactCanSeeUs(acknowledgement.peer) else { return }
        do {
            switch acknowledgement.kind {
            case .deliveryReceipt:
                try await messageModule.sendReceipt(to: acknowledgement.peer, forMessage: acknowledgement.stanzaId)
            case .chatMarker:
                try await messageModule.sendMarker(.received, to: acknowledgement.peer, forMessage: acknowledgement.stanzaId)
            }
        } catch {
            log("Could not send an acknowledgement: \(error.localizedDescription)")
        }
    }

    /// Marks a conversation as read and, if the user allows, tells the sender.
    func markRead(conversationId: Int64) async throws {
        guard let marker = try await store.acknowledgeRead(conversationId: conversationId) else { return }
        guard privacy.sendsReadMarkers, isConnected, await contactCanSeeUs(marker.conversationJid) else { return }
        do {
            try await messageModule.sendMarker(.displayed, to: marker.conversationJid, forMessage: marker.stanzaId)
        } catch {
            log("Could not send a read marker: \(error.localizedDescription)")
        }
    }

    // MARK: Typing

    func setComposing(_ composing: Bool, with peer: String) {
        let state: ChatStateKind = composing ? .composing : .paused
        guard privacy.sendsTypingState, isConnected, lastSentState[peer] != state else { return }
        // Pausing makes sense only after composing was announced.
        if !composing, lastSentState[peer] != .composing { return }
        guard client.module(.chatStateNotifications).hasSupport(jid: BareJID(peer)) else { return }
        lastSentState[peer] = state
        Task { [weak self] in
            guard let self, await self.contactCanSeeUs(peer) else { return }
            try? await self.messageModule.sendChatState(state, to: peer)
        }
    }

    // MARK: Reactions

    /// Tells the other side what we reacted with. Nothing is queued: without a connection, or in a group we are not in,
    /// this throws and the caller keeps the reaction to itself.
    func sendReactions(_ emojis: [String], toMessage targetId: String, in conversation: String, kind: ConversationKind) async throws {
        guard isConnected else { throw ReactionError.offline }
        if kind == .groupchat, !joinedRooms.contains(conversation) { throw ReactionError.notInGroup }
        try await messageModule.sendReactions(emojis, toMessage: targetId, in: conversation, kind: kind)
    }

    // MARK: Outbox

    /// Sends every queued message, oldest first. Safe to call at any time; runs one pass at a time.
    func flushOutbox() {
        flushRequested = true
        guard !isFlushing else { return }
        isFlushing = true
        Task { [weak self] in await self?.runFlush() }
    }

    /// False when the lock was let go of from outside, because the process was about to be suspended: the pass stops
    /// there instead of sending on without it, and the next one starts afresh.
    private var stillHoldsOutbox: Bool { outboxLock?.isHeld ?? true }

    private func runFlush() async {
        defer { isFlushing = false }
        guard flushRequested, isConnected else { return }
        if let outboxLock {
            guard outboxLock.tryAcquire() else {
                // The extension is sending; what it leaves undone is picked up on the next pass.
                scheduleFlushRetry(after: Self.outboxBusyRetry)
                return
            }
        }
        defer { outboxLock?.release() }
        while flushRequested {
            flushRequested = false
            guard isConnected else { return }
            guard stillHoldsOutbox else { return scheduleFlushRetry(after: Self.outboxBusyRetry) }
            let items: [OutgoingItem]
            do {
                items = try await store.pendingOutgoingItems(accountId: accountId)
            } catch {
                log("Could not read the outbox: \(error.localizedDescription)")
                return
            }
            for pending in items {
                guard isConnected else { return }
                guard stillHoldsOutbox else { return scheduleFlushRetry(after: Self.outboxBusyRetry) }
                var item = pending
                var members: [String] = []
                if item.kind == .groupchat {
                    // A message for a room we are not in stays queued; joining the room flushes it.
                    guard joinedRooms.contains(item.conversationJid) else { continue }
                    if item.message.isEncrypted {
                        // Who can read it is settled before anything is uploaded, so an impossible message uploads nothing.
                        do {
                            guard let groupRecipients else { throw OMEMOSendFailure.unavailable }
                            members = try await groupRecipients(item.conversationJid)
                        } catch let failure as OMEMOSendFailure {
                            log("An encrypted group message was not sent: \(failure.code)")
                            await failMessage(item, code: failure.code)
                            continue
                        } catch {
                            log("Could not list the members of a group: \(error.localizedDescription)")
                            scheduleFlushRetry()
                            return
                        }
                    }
                } else if item.kind != .chat {
                    continue
                }
                if let file = item.attachments.first(where: { !$0.isUploaded }) {
                    // The file goes up first. When that cannot be done now, later messages still go out.
                    guard let uploaded = await upload(file, for: item) else { continue }
                    item.attachments = item.attachments.map { $0.id == file.id ? uploaded : $0 }
                    guard isConnected else { return }
                }
                do {
                    // The user may have deleted or edited the message while it waited for keys or an upload.
                    guard let body = try await store.pendingBody(messageId: item.message.id ?? 0) else { continue }
                    item.message.body = body
                    let uncovered: [String]
                    do {
                        uncovered = try await messageModule.send(item, members: members)
                    } catch let error where !(error is OMEMOSendFailure) && isConnected {
                        // The connection is fine, so this message alone is in trouble (say, its contact's server does
                        // not answer): the ones behind it go on instead of waiting.
                        log("Could not send a message: \(error.localizedDescription)")
                        await holdBack(item)
                        continue
                    }
                    sendFailingSince[item.message.stanzaId] = nil
                    if item.kind == .chat { lastSentState[item.conversationJid] = .active }
                    if item.kind == .chat, item.conversationJid == ownJid { noteWritten(item) }
                    if item.kind == .groupchat, item.message.isEncrypted {
                        groupEncryptionGaps?(item.conversationJid, uncovered)
                    }
                    try await store.updateStatus(
                        conversationId: item.message.conversationId, stanzaId: item.message.stanzaId, to: .sent)
                } catch let failure as OMEMOSendFailure {
                    // Sending can never work as it is; the user decides (retry, or switch encryption off). Later messages go on.
                    log("An encrypted message was not sent: \(failure.code)")
                    await failMessage(item, code: failure.code)
                } catch {
                    log("Could not send a message: \(error.localizedDescription)")
                    if item.message.isEncrypted { scheduleFlushRetry() }
                    return
                }
            }
            await flushActions()
        }
    }

    /// Sends the corrections and retractions the user made, once the messages they refer to are out.
    private func flushActions() async {
        let actions: [PendingMessageAction]
        do {
            actions = try await store.pendingActions(accountId: accountId)
        } catch {
            log("Could not read the pending changes: \(error.localizedDescription)")
            return
        }
        for pending in actions {
            guard isConnected else { return }
            let isRoom = pending.conversationKind == .groupchat
            // A change to a message in a room we are not in stays queued; joining the room flushes it.
            let isReachable = isRoom ? joinedRooms.contains(pending.conversationJid) : pending.conversationKind == .chat
            guard isReachable else { continue }
            do {
                switch pending.action.kind {
                case .correction:
                    var members: [String] = []
                    if isRoom, pending.targetIsEncrypted {
                        guard let groupRecipients else { throw OMEMOSendFailure.unavailable }
                        members = try await groupRecipients(pending.conversationJid)
                    }
                    let uncovered = try await messageModule.sendCorrection(pending, members: members)
                    if isRoom, pending.targetIsEncrypted { groupEncryptionGaps?(pending.conversationJid, uncovered) }
                case .retraction:
                    // A room knows a message by the id it gave it; until that id is known the retraction waits.
                    if isRoom, pending.targetServerId == nil { continue }
                    try await messageModule.sendRetraction(pending)
                }
                try await store.completeAction(id: pending.action.id ?? 0)
            } catch let failure as OMEMOSendFailure {
                // It stays queued, for when the keys or the trust that are missing are sorted out; nothing is sent in the clear.
                log("A correction was not sent: \(failure.code)")
            } catch {
                log("Could not send a change to a message: \(error.localizedDescription)")
                if pending.targetIsEncrypted { scheduleFlushRetry() }
                return
            }
        }
    }

    /// Uploads the file of a queued message and records where it went. Returns the attachment as it is now, or `nil`
    /// when the file is not up: a permanent failure fails the message, a temporary one leaves it queued for later.
    private func upload(_ file: Attachment, for item: OutgoingItem) async -> Attachment? {
        let key = item.message.stanzaId
        do {
            let result = try await transfer.upload(file, encrypted: item.message.isEncrypted)
            try await store.setAttachmentUploaded(id: file.id ?? 0, url: result.url, secret: result.secret)
            uploadAttempts[key] = nil
            var uploaded = file
            uploaded.url = result.url
            uploaded.encryptionSecret = result.secret
            return uploaded
        } catch let failure as UploadFailure {
            log("A file was not uploaded: \(failure.code)")
            let attempts = (uploadAttempts[key] ?? 0) + 1
            if failure.isPermanent || attempts >= Self.maxUploadAttempts {
                uploadAttempts[key] = nil
                await failMessage(item, code: failure.code)
            } else {
                uploadAttempts[key] = attempts
                scheduleFlushRetry()
            }
        } catch {
            log("A file was not uploaded: \(error.localizedDescription)")
            scheduleFlushRetry()
        }
        return nil
    }

    private static let maxUploadAttempts = 4

    /// A message that keeps failing for reasons of its own is tried again later, and given up on after a while so the
    /// user can decide; meanwhile the messages behind it are not held up.
    private func holdBack(_ item: OutgoingItem) async {
        let key = item.message.stanzaId
        let since = sendFailingSince[key] ?? Date()
        sendFailingSince[key] = since
        if Date().timeIntervalSince(since) >= Self.sendGiveUpAfter {
            sendFailingSince[key] = nil
            await failMessage(item, code: nil)
        } else {
            scheduleFlushRetry()
        }
    }

    private static let sendGiveUpAfter: TimeInterval = 300

    private func failMessage(_ item: OutgoingItem, code: String?) async {
        do {
            _ = try await store.updateStatus(
                conversationId: item.message.conversationId, stanzaId: item.message.stanzaId, to: .failed, error: code)
        } catch {
            log("Could not mark a message as not sent: \(error.localizedDescription)")
        }
    }

    /// Fetches a file somebody shared and keeps it on this device, ready to open.
    func downloadAttachment(_ attachment: Attachment, maxBytes: Int64) async throws {
        let localPath = try await transfer.download(attachment, maxBytes: maxBytes)
        try await store.setAttachmentLocalPath(id: attachment.id ?? 0, localPath: localPath)
    }

    /// Encrypted messages depend on the contact's server answering, and files on the upload service; try again a
    /// little later.
    private func scheduleFlushRetry(after delay: TimeInterval = 30) {
        let due = Date().addingTimeInterval(delay)
        // A retry that is already due sooner stays.
        if let existing = flushRetryDue, existing > Date(), existing <= due { return }
        flushRetryTask?.cancel()
        flushRetryDue = due
        flushRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.flushOutbox()
        }
    }

    private static let outboxBusyRetry: TimeInterval = 5

    // MARK: Archive (XEP-0313)

    private func observeArchive(me: String) {
        let mam = client.module(.mam)
        Self.archiveSubscription(mam: mam, queries: queries, omemo: omemo, pipeline: pipeline).store(in: &cancellables)
        accountArchiveSource = me
        // Archive support is learned from service discovery, shortly after the stream starts.
        mam.$availableVersions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.startArchiveSyncIfReady() }
            }
            .store(in: &cancellables)
    }

    /// Runs on Martin's queue, hence not tied to the main actor.
    private nonisolated static func archiveSubscription(
        mam: MessageArchiveManagementModule, queries: QueryRegistry, omemo: OMEMOService?,
        pipeline: AsyncStream<PipelineItem>.Continuation
    ) -> AnyCancellable {
        mam.archivedMessagesPublisher.sink { received in
            // Only the archive that was asked (ours, or one room's); anything else is not a conversation of ours.
            guard let entry = queries.entry(received.query.id), received.source.description.lowercased() == entry.source else { return }
            queries.noteResult(received.query.id)
            let origin = MessageOrigin.archive(id: received.messageId, timestamp: received.timestamp, isCatchUp: entry.isCatchUp)
            MintzoMessageModule.deliver(received.message, origin: origin, omemo: omemo) { message, origin in
                pipeline.yield(.stanza(message, origin))
            }
        }
    }

    private func startArchiveSyncIfReady() {
        guard needsArchiveSync, !isSyncing, isConnected, client.module(.mam).isAvailable else { return }
        needsArchiveSync = false
        isSyncing = true
        Task { [weak self] in await self?.syncArchive() }
    }

    private func syncArchive() async {
        defer { isSyncing = false }
        do {
            do {
                try await catchUp()
            } catch XMPPError.item_not_found {
                // The server no longer knows our last position: start over from the latest messages.
                log("The archive position is gone; loading the latest messages")
                try await store.clearArchiveAnchor(accountId: accountId)
                try await catchUp()
            }
            archiveRetries = 0
        } catch {
            needsArchiveSync = true
            log("Archive sync failed: \(error.localizedDescription)")
            scheduleArchiveRetry()
        }
    }

    /// A failed catch-up is tried again a few times, a little later; after that it waits for the next stream.
    private func scheduleArchiveRetry() {
        guard isConnected, archiveRetries < Self.archiveRetryDelays.count else { return }
        let delay = Self.archiveRetryDelays[archiveRetries]
        archiveRetries += 1
        archiveRetryTask?.cancel()
        archiveRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.startArchiveSyncIfReady()
        }
    }

    private static let archiveRetryDelays: [TimeInterval] = [10, 30, 90]

    private func catchUp() async throws {
        let pageSize = 100
        guard var cursor = try await store.archiveAnchor(accountId: accountId) else {
            // First run: the newest messages are history, not news.
            let page = try await queryArchive(rsm: RSM.Query(lastItems: pageSize), isCatchUp: false)
            if let last = page.rsm?.last { pipeline.yield(.setAnchor(last)) }
            return
        }
        // The position moves only with archive pages, never with live messages, so a dropped connection cannot skip a gap.
        for _ in 0..<50 {
            let page = try await queryArchive(rsm: RSM.Query(after: cursor, max: pageSize), isCatchUp: true)
            guard let last = page.rsm?.last else { return }
            pipeline.yield(.setAnchor(last))
            cursor = last
            if page.complete { return }
        }
    }

    /// Fetches one page of older messages exchanged with `peer`, or of a room's history. Returns whether there may be more.
    func loadEarlier(with peer: String) async -> Bool {
        let isRoom = roomNicknames[peer] != nil
        let hasRoomArchive = roomArchives[peer] != nil
        guard isConnected, isRoom ? hasRoomArchive : client.module(.mam).isAvailable,
            loadingEarlier.insert(peer).inserted
        else { return false }
        defer { loadingEarlier.remove(peer) }
        do {
            let pageSize = 50
            let rsm: RSM.Query
            if let oldest = try await store.oldestArchiveId(accountId: accountId, conversationJid: peer) {
                rsm = RSM.Query(before: oldest, max: pageSize)
            } else {
                rsm = RSM.Query(lastItems: pageSize)
            }
            let page = try await queryArchive(with: isRoom ? nil : peer, room: isRoom ? peer : nil, rsm: rsm, isCatchUp: false)
            return !page.complete
        } catch {
            log("Could not load earlier messages: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: One chat's archive

    private static let chatSyncInterval: TimeInterval = 60

    /// Brings the archive of one chat up to date when the chat is opened. The account archive is only caught up when the
    /// stream starts, so a message that never arrived live (written while this device was away, or addressed to our own
    /// address by another client) would otherwise stay missing. Asks for what the archive holds from a little before the
    /// newest stored message; what is stored already is recognised and left alone.
    func syncConversation(with peer: String) async {
        // While the whole account is being caught up the same messages are on their way.
        guard isConnected, roomNicknames[peer] == nil, !isSyncing, client.module(.mam).isAvailable else { return }
        if let last = chatSyncs[peer], Date().timeIntervalSince(last) < Self.chatSyncInterval { return }
        guard syncingChats.insert(peer).inserted else { return }
        defer { syncingChats.remove(peer) }
        let started = Date()
        chatSyncs[peer] = started
        do {
            guard let newest = try await store.newestMessageDate(accountId: accountId, conversationJid: peer) else { return }
            // From where this chat was last read, or from the start of the session (what came before was read then, with
            // the whole account): the newest stored message may be one that arrived live after a gap. The margin is for
            // clocks that differ and for messages written in the same second.
            let since = min(newest, chatsSynced[peer] ?? sessionStartedAt ?? newest).addingTimeInterval(-300)
            var received = 0
            var pages = 0
            var after: String?
            var isComplete = false
            while pages < 10, !isComplete {
                let rsm = after.map { RSM.Query(after: $0, max: 100) } ?? RSM.Query(max: 100)
                let (page, count) = try await queryArchiveCounting(with: peer, since: since, rsm: rsm, isCatchUp: true)
                pages += 1
                received += count
                after = page.rsm?.last
                isComplete = page.complete || after == nil
            }
            if isComplete { chatsSynced[peer] = started }
            log("Archive of \(peer.lowercased() == accountArchiveSource.lowercased() ? "the notes to ourselves" : "a chat") read on opening: \(received) message(s) in \(pages) page(s)")
        } catch {
            log("The archive of a chat could not be read on opening: \(error.localizedDescription)")
        }
    }

    // MARK: Room archives

    /// Brings a room's history up to date after joining. Rooms without an archive rely on the history the room sends itself.
    private func syncRoomArchive(_ room: String) async {
        guard roomArchives[room] != nil, syncingRooms.insert(room).inserted else { return }
        defer { syncingRooms.remove(room) }
        do {
            do {
                try await catchUpRoom(room)
            } catch XMPPError.item_not_found {
                log("The position in \(room) is gone; loading its latest messages")
                _ = try await queryArchive(room: room, rsm: RSM.Query(lastItems: 50), isCatchUp: false)
            }
        } catch {
            log("Could not load the history of \(room): \(error.localizedDescription)")
        }
    }

    private func catchUpRoom(_ room: String) async throws {
        let pageSize = 100
        guard var cursor = try await store.newestArchiveId(accountId: accountId, conversationJid: room) else {
            // Nothing stored yet: what the room has is history, not news.
            _ = try await queryArchive(room: room, rsm: RSM.Query(lastItems: 50), isCatchUp: false)
            return
        }
        for _ in 0..<20 {
            let page = try await queryArchive(room: room, rsm: RSM.Query(after: cursor, max: pageSize), isCatchUp: true)
            guard let last = page.rsm?.last else { return }
            cursor = last
            if page.complete { return }
        }
    }

    /// Queries our own archive, or a room's when `room` is given.
    private func queryArchive(
        with peer: String? = nil, room: String? = nil, rsm: RSM.Query, isCatchUp: Bool
    ) async throws -> MessageArchiveManagementModule.QueryResult {
        try await queryArchiveCounting(with: peer, room: room, rsm: rsm, isCatchUp: isCatchUp).page
    }

    /// The same, also saying how many messages the archive sent.
    private func queryArchiveCounting(
        with peer: String? = nil, room: String? = nil, since: Date? = nil, rsm: RSM.Query, isCatchUp: Bool
    ) async throws -> (page: MessageArchiveManagementModule.QueryResult, received: Int) {
        let mam = client.module(.mam)
        let version: MessageArchiveManagementModule.Version
        if let room {
            guard let roomVersion = roomArchives[room] else { throw XMPPError.feature_not_implemented }
            version = roomVersion
        } else {
            guard let accountVersion = mam.availableVersions.first else { throw XMPPError.feature_not_implemented }
            version = accountVersion
        }
        let form = MAMQueryForm(version: version)
        if let peer { form.with = Martin.JID(peer) }
        if let since { form.start = since.formatted(.iso8601) }
        let queryId = UUID().uuidString
        queries.register(queryId, source: room ?? accountArchiveSource, isCatchUp: isCatchUp)
        // While history is replayed OMEMO postpones key republishing and session repair until the end.
        if archiveReaders == 0 { omemo?.archiveSyncStarted() }
        archiveReaders += 1
        defer {
            archiveReaders -= 1
            if archiveReaders == 0 { omemo?.archiveSyncFinished() }
        }
        let page: MessageArchiveManagementModule.QueryResult
        do {
            page = try await Self.runQuery(
                mam: mam, version: version, component: room.map { Martin.JID($0) }, form: form, queryId: queryId, rsm: rsm)
        } catch {
            queries.remove(queryId)
            throw error
        }
        return (page, queries.remove(queryId))
    }

    /// Martin calls the completion handler on its own queue, so the closure must not be tied to the main actor.
    private nonisolated static func runQuery(
        mam: MessageArchiveManagementModule, version: MessageArchiveManagementModule.Version, component: Martin.JID?,
        form: MAMQueryForm, queryId: String, rsm: RSM.Query
    ) async throws -> MessageArchiveManagementModule.QueryResult {
        try await withCheckedThrowingContinuation { continuation in
            mam.queryItems(version: version, componentJid: component, query: form, queryId: queryId, rsm: rsm) { result in
                continuation.resume(with: result)
            }
        }
    }
}
