import Combine
import Foundation
import Martin
import MintzaCore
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

/// A message that just arrived live, for notifications.
public struct IncomingNotice: Sendable, Equatable {
    public var conversationJid: String
    public var body: String
    /// Encrypted content that could not be read, so there is no text to show.
    public var isUnreadable: Bool
}

/// Work for the inbound pipeline. Everything goes through one queue so database writes keep the order of the stream.
private enum PipelineItem: Sendable {
    case stanza(InboundMessage, MessageOrigin)
    case setAnchor(String)
}

/// Whether the messages of a running archive query are news or old history; read from Martin's queue.
private final class QueryRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var catchUp: [String: Bool] = [:]

    func register(_ id: String, isCatchUp: Bool) {
        lock.lock()
        catchUp[id] = isCatchUp
        lock.unlock()
    }

    func isCatchUp(_ id: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return catchUp[id]
    }

    func remove(_ id: String) {
        lock.lock()
        catchUp[id] = nil
        lock.unlock()
    }
}

/// One-to-one messaging of an account: stores what arrives, sends what the user wrote, and keeps both
/// sides informed (receipts, read markers, typing). Also keeps the local history in step with the server archive.
@MainActor
@Observable
final class ChatTransport {
    /// Bare addresses of contacts that are typing right now.
    private(set) var typingJids: Set<String> = []
    var privacy = ChatPrivacy()
    @ObservationIgnored var onIncomingMessage: (@MainActor (IncomingNotice) -> Void)?

    let messageModule: MintzaMessageModule

    @ObservationIgnored private let accountId: Int64
    @ObservationIgnored private let store: MintzaCore.ChatStore
    @ObservationIgnored private let client: XMPPClient
    @ObservationIgnored private let omemo: OMEMOService?
    @ObservationIgnored private let interpreter: MessageInterpreter
    @ObservationIgnored var log: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored private let pipeline: AsyncStream<PipelineItem>.Continuation
    @ObservationIgnored private let queries = QueryRegistry()
    @ObservationIgnored private var pipelineTask: Task<Void, Never>?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var flushRetryTask: Task<Void, Never>?
    @ObservationIgnored private var tracker = TypingTracker()
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var lastSentState: [String: ChatStateKind] = [:]
    @ObservationIgnored private var isFlushing = false
    @ObservationIgnored private var flushRequested = false
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var needsArchiveSync = false
    @ObservationIgnored private var loadingEarlier: Set<String> = []
    @ObservationIgnored private var archiveReaders = 0

    init(accountId: Int64, me: MintzaCore.JID, store: MintzaCore.ChatStore, client: XMPPClient, omemo: OMEMOService?) {
        self.accountId = accountId
        self.store = store
        self.client = client
        self.omemo = omemo
        self.interpreter = MessageInterpreter(accountId: accountId, me: me)

        let (stream, continuation) = AsyncStream<PipelineItem>.makeStream()
        self.pipeline = continuation
        self.messageModule = MintzaMessageModule(omemo: omemo) { message, origin in
            continuation.yield(.stanza(message, origin))
        }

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
        cancellables.removeAll()
    }

    private var isConnected: Bool {
        if case .connected = client.state { return true }
        return false
    }

    // MARK: Stream lifecycle

    func streamStarted(resumed: Bool) {
        flushOutbox()
        if !resumed {
            lastSentState.removeAll()
            needsArchiveSync = true
            Task { [weak self] in await self?.enableCarbons() }
        }
        startArchiveSyncIfReady()
    }

    func streamEnded() {
        tracker.removeAll()
        typingJids = []
        expiryTask?.cancel()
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
        case .stanza(let message, let origin):
            for event in interpreter.interpret(message, origin: origin) {
                await apply(event, origin: origin)
            }
        }
    }

    private func apply(_ event: InboundEvent, origin: MessageOrigin) async {
        do {
            switch event {
            case .message(let incoming, let acknowledgement):
                let result = try await store.ingest(incoming)
                var isNew = false
                if case .inserted = result { isNew = true }
                // Catch-up copies are acknowledged only once, when they are new; live ones always, as the sender may be retrying.
                if let acknowledgement, isNew || origin == .live { await acknowledge(acknowledgement) }
                if isNew, origin == .live, incoming.countsAsUnread {
                    onIncomingMessage?(IncomingNotice(
                        conversationJid: incoming.conversationJid, body: incoming.body, isUnreadable: incoming.decryptionFailed))
                }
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
        guard let contact = try? await store.contact(accountId: accountId, jid: peer) else { return false }
        return contact.subscription == .from || contact.subscription == .both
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

    // MARK: Outbox

    /// Sends every queued message, oldest first. Safe to call at any time; runs one pass at a time.
    func flushOutbox() {
        flushRequested = true
        guard !isFlushing else { return }
        isFlushing = true
        Task { [weak self] in await self?.runFlush() }
    }

    private func runFlush() async {
        defer { isFlushing = false }
        while flushRequested {
            flushRequested = false
            guard isConnected else { return }
            let items: [OutgoingItem]
            do {
                items = try await store.pendingOutgoingItems(accountId: accountId)
            } catch {
                log("Could not read the outbox: \(error.localizedDescription)")
                return
            }
            for item in items where item.kind == .chat {
                guard isConnected else { return }
                do {
                    try await messageModule.send(item)
                    lastSentState[item.conversationJid] = .active
                    try await store.updateStatus(
                        conversationId: item.message.conversationId, stanzaId: item.message.stanzaId, to: .sent)
                } catch let failure as OMEMOSendFailure {
                    // Sending can never work as it is; the user decides (retry, or switch encryption off). Later messages go on.
                    log("An encrypted message was not sent: \(failure.code)")
                    _ = try? await store.updateStatus(
                        conversationId: item.message.conversationId, stanzaId: item.message.stanzaId, to: .failed,
                        error: failure.code)
                } catch {
                    log("Could not send a message: \(error.localizedDescription)")
                    if item.message.isEncrypted { scheduleFlushRetry() }
                    return
                }
            }
        }
    }

    /// Encrypted messages depend on the contact's server answering; try again a little later.
    private func scheduleFlushRetry() {
        flushRetryTask?.cancel()
        flushRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.flushOutbox()
        }
    }

    // MARK: Archive (XEP-0313)

    private func observeArchive(me: String) {
        let mam = client.module(.mam)
        Self.archiveSubscription(mam: mam, me: me, queries: queries, omemo: omemo, pipeline: pipeline).store(in: &cancellables)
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
        mam: MessageArchiveManagementModule, me: String, queries: QueryRegistry, omemo: OMEMOService?,
        pipeline: AsyncStream<PipelineItem>.Continuation
    ) -> AnyCancellable {
        mam.archivedMessagesPublisher.sink { received in
            // Only our own archive; anything else (a room, a component) is not a conversation of ours.
            guard received.source.description.lowercased() == me, let isCatchUp = queries.isCatchUp(received.query.id) else { return }
            let origin = MessageOrigin.archive(id: received.messageId, timestamp: received.timestamp, isCatchUp: isCatchUp)
            MintzaMessageModule.deliver(received.message, origin: origin, omemo: omemo) { message, origin in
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
        } catch {
            needsArchiveSync = true
            log("Archive sync failed: \(error.localizedDescription)")
        }
    }

    private func catchUp() async throws {
        let pageSize = 100
        guard var cursor = try await store.archiveAnchor(accountId: accountId) else {
            // First run: the newest messages are history, not news.
            let page = try await queryArchive(with: nil, rsm: RSM.Query(lastItems: pageSize), isCatchUp: false)
            if let last = page.rsm?.last { pipeline.yield(.setAnchor(last)) }
            return
        }
        // The position moves only with archive pages, never with live messages, so a dropped connection cannot skip a gap.
        for _ in 0..<50 {
            let page = try await queryArchive(with: nil, rsm: RSM.Query(after: cursor, max: pageSize), isCatchUp: true)
            guard let last = page.rsm?.last else { return }
            pipeline.yield(.setAnchor(last))
            cursor = last
            if page.complete { return }
        }
    }

    /// Fetches one page of older messages exchanged with `peer`. Returns whether there may be more.
    func loadEarlier(with peer: String) async -> Bool {
        guard isConnected, client.module(.mam).isAvailable, loadingEarlier.insert(peer).inserted else { return false }
        defer { loadingEarlier.remove(peer) }
        do {
            let pageSize = 50
            let rsm: RSM.Query
            if let oldest = try await store.oldestArchiveId(accountId: accountId, conversationJid: peer) {
                rsm = RSM.Query(before: oldest, max: pageSize)
            } else {
                rsm = RSM.Query(lastItems: pageSize)
            }
            let page = try await queryArchive(with: peer, rsm: rsm, isCatchUp: false)
            return !page.complete
        } catch {
            log("Could not load earlier messages: \(error.localizedDescription)")
            return false
        }
    }

    private func queryArchive(with peer: String?, rsm: RSM.Query, isCatchUp: Bool) async throws -> MessageArchiveManagementModule.QueryResult {
        let mam = client.module(.mam)
        guard let version = mam.availableVersions.first else { throw XMPPError.feature_not_implemented }
        let form = MAMQueryForm(version: version)
        if let peer { form.with = Martin.JID(peer) }
        let queryId = UUID().uuidString
        queries.register(queryId, isCatchUp: isCatchUp)
        // While history is replayed OMEMO postpones key republishing and session repair until the end.
        if archiveReaders == 0 { omemo?.module.mamSyncStarted(for: nil) }
        archiveReaders += 1
        defer {
            queries.remove(queryId)
            archiveReaders -= 1
            if archiveReaders == 0, let module = omemo?.module {
                DispatchQueue.global().async { module.mamSyncFinished(for: nil) }
            }
        }
        return try await Self.runQuery(mam: mam, version: version, form: form, queryId: queryId, rsm: rsm)
    }

    /// Martin calls the completion handler on its own queue, so the closure must not be tied to the main actor.
    private nonisolated static func runQuery(
        mam: MessageArchiveManagementModule, version: MessageArchiveManagementModule.Version,
        form: MAMQueryForm, queryId: String, rsm: RSM.Query
    ) async throws -> MessageArchiveManagementModule.QueryResult {
        try await withCheckedThrowingContinuation { continuation in
            mam.queryItems(version: version, query: form, queryId: queryId, rsm: rsm) { result in
                continuation.resume(with: result)
            }
        }
    }
}
