import Combine
import Foundation
import Martin
import MintzoCore

/// What the notification extension does when a push arrives while the app is not running: signs in with a minimal
/// session (no presence, so the server keeps routing messages to the archive), reads the newest messages of the
/// account archive (XEP-0313), decrypts and stores what is new, and reports it so the alert can say what was written.
///
/// The extension and the app share one database and one set of OMEMO keys. The cross-process lock is held for the
/// whole run, so the ratchet never moves under the app's feet, and what was decrypted is stored before the lock goes.
@MainActor
public final class PushCatchUp {
    public enum Failure: Error, Sendable, Equatable, CustomStringConvertible {
        /// The app has not finished its first sync: whatever is in the archive is history, not news.
        case notSynced
        /// The app (or another extension run) kept the lock for too long.
        case busy
        case connection(ConnectionFailure)
        case noArchive
        case timedOut

        public var description: String {
            switch self {
            case .notSynced: return "the app has not synced yet"
            case .busy: return "another process is using the keys"
            case .connection(let failure): return "connection failed (\(failure))"
            case .noArchive: return "the server has no message archive"
            case .timedOut: return "ran out of time"
            }
        }
    }

    private struct Item: Sendable {
        let message: InboundMessage
        let origin: MessageOrigin
    }

    /// The newest items asked from the archive. Receipts and markers are archived too, so it is more than the
    /// handful of messages worth showing.
    private static let pageSize = 30
    /// An unreadable message is never stored (see `handle`), so it would be reported again by every later run; only a
    /// recent one is news.
    private static let unreadableFreshness: TimeInterval = 180

    private let accountId: Int64
    private let jid: String
    private let password: String
    private let store: MintzoCore.ChatStore
    private let lockURL: URL
    private let appInfo: XMPPAccountSession.AppInfo
    private let log: @Sendable (String) -> Void

    private var news: [IncomingNotice] = []
    private var sawEncryptedContent = false

    public init(
        accountId: Int64, jid: String, password: String, store: MintzoCore.ChatStore, lockURL: URL,
        appInfo: XMPPAccountSession.AppInfo, log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.accountId = accountId
        self.jid = jid
        self.password = password
        self.store = store
        self.lockURL = lockURL
        self.appInfo = appInfo
        self.log = log
    }

    /// The new messages of one-to-one chats, oldest first. When something went wrong after some messages were stored
    /// those are returned anyway: the app will not announce them again.
    public func run(timeout: TimeInterval = 20) async throws -> [IncomingNotice] {
        let deadline = Date().addingTimeInterval(timeout)
        guard try await store.archiveAnchor(accountId: accountId) != nil else { throw Failure.notSynced }
        let lock = ProcessLock(url: lockURL)
        guard await lock.acquire(timeout: min(10, timeout / 2)) else { throw Failure.busy }
        defer { lock.release() }

        let client = XMPPClient()
        client.connectionConfiguration.userJid = BareJID(jid)
        client.connectionConfiguration.credentials = .password(password: password, authenticationName: nil, cache: nil)
        let selector = EndpointSelector()
        selector.onEvent = log
        let domain = BareJID(jid).domain
        ConnectorSetup.configure(client, domain: domain, selector: selector)

        let directory = RoomDirectory(store: store, accountId: accountId)
        let omemo = OMEMOService(
            accountId: accountId, ownJid: OMEMOAddress.bare(jid), chat: store, directory: directory,
            processLock: lock, holdsProcessLock: true)
        let (stream, continuation) = AsyncStream<Item>.makeStream()
        let messageModule = MintzoMessageModule(omemo: omemo) { message, origin in
            continuation.yield(Item(message: message, origin: origin))
        }
        Self.register(on: client, omemo: omemo, messages: messageModule, appInfo: appInfo)

        let me = MintzoCore.JID(jid) ?? MintzoCore.JID(local: nil, domain: domain)!
        let interpreter = MessageInterpreter(accountId: accountId, me: me)
        let consumer = Task { await self.consume(stream, interpreter: interpreter, messages: messageModule) }

        var failure: Error?
        do {
            try await connect(client, selector: selector, deadline: min(deadline, Date().addingTimeInterval(15)))
            try await fetchNewest(client, me: me.bareString, omemo: omemo, continuation: continuation, deadline: deadline)
        } catch {
            failure = error
        }
        continuation.finish()
        await consumer.value

        if let omemo {
            // Keys used up by the messages just read are replaced and new sessions are confirmed to the sender.
            await omemo.archiveSyncFinishedAndWait()
            if failure == nil, sawEncryptedContent {
                try? await Task.sleep(for: .seconds(min(2, max(0, deadline.timeIntervalSinceNow))))
            }
        }
        try? await client.disconnect(force: true)

        if let failure, news.isEmpty { throw failure }
        return news
    }

    // MARK: Session

    private static func register(
        on client: XMPPClient, omemo: OMEMOService?, messages: MintzoMessageModule, appInfo: XMPPAccountSession.AppInfo
    ) {
        let modules = client.modulesManager
        modules.register(SecureAuthModule(isEncrypted: { [weak client] in client.map(ConnectorSetup.isEncrypted) ?? false }))
        modules.register(StreamFeaturesModule())
        modules.register(SaslModule())
        modules.register(ResourceBinderModule())
        modules.register(SessionEstablishmentModule())
        // The archive and OMEMO learn what the server supports from service discovery and publish through PEP.
        modules.register(DiscoveryModule(identity: DiscoveryModule.Identity(category: "client", type: "phone", name: appInfo.name)))
        modules.register(MessageArchiveManagementModule())
        modules.register(PubSubModule())
        if let omemo { modules.register(omemo.module) }
        modules.register(messages)
    }

    private func connect(_ client: XMPPClient, selector: EndpointSelector, deadline: Date) async throws {
        // A stream that never gets ready would otherwise wait for ever.
        let watchdog = Task { [client] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            if !Task.isCancelled, client.state != .connected() { try? await client.disconnect(force: true) }
        }
        defer { watchdog.cancel() }

        while true {
            do {
                try await client.loginAndWait()
                // Martin carries on without TLS when the server's STARTTLS offer is stripped; nothing has been sent yet.
                guard ConnectorSetup.isEncrypted(client) else {
                    try? await client.disconnect(force: true)
                    throw XMPPClient.State.DisconnectionReason.none
                }
                selector.markWorking()
                return
            } catch let reason as XMPPClient.State.DisconnectionReason {
                let failure = XMPPAccountSession.failure(from: reason)
                guard failure.isTransportFailure, deadline > Date(), selector.markCurrentFailed() else {
                    throw Failure.connection(Date() >= deadline ? .timeout : failure)
                }
                // Martin publishes the new state before the client is ready for another login.
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    // MARK: Archive

    private func fetchNewest(
        _ client: XMPPClient, me: String, omemo: OMEMOService?, continuation: AsyncStream<Item>.Continuation, deadline: Date
    ) async throws {
        let mam = client.module(.mam)
        // Service discovery runs right after the stream is ready.
        while !mam.isAvailable {
            guard Date() < deadline else { throw Failure.timedOut }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let version = mam.availableVersions.first else { throw Failure.noArchive }

        let queryId = UUID().uuidString
        let subscription = Self.subscribe(mam: mam, queryId: queryId, source: me.lowercased(), omemo: omemo, continuation: continuation)
        defer { subscription.cancel() }
        // While history is replayed OMEMO postpones key replacement and session repair until the end.
        omemo?.archiveSyncStarted()
        // No cursor: the app's own position in the archive stays where it is, so it still reads all of it.
        _ = try await Self.runQuery(
            mam: mam, version: version, form: MAMQueryForm(version: version), queryId: queryId,
            rsm: RSM.Query(lastItems: Self.pageSize), deadline: deadline)
    }

    /// Runs on Martin's queue, hence not tied to the main actor.
    private nonisolated static func subscribe(
        mam: MessageArchiveManagementModule, queryId: String, source: String, omemo: OMEMOService?,
        continuation: AsyncStream<Item>.Continuation
    ) -> AnyCancellable {
        mam.archivedMessagesPublisher.sink { received in
            guard received.query.id == queryId, received.source.description.lowercased() == source else { return }
            let origin = MessageOrigin.archive(id: received.messageId, timestamp: received.timestamp, isCatchUp: true)
            MintzoMessageModule.deliver(received.message, origin: origin, omemo: omemo) { message, origin in
                continuation.yield(Item(message: message, origin: origin))
            }
        }
    }

    /// Martin calls the completion handler on its own queue, and not at all when the connection is lost: the deadline
    /// ends the wait either way.
    private nonisolated static func runQuery(
        mam: MessageArchiveManagementModule, version: MessageArchiveManagementModule.Version, form: MAMQueryForm,
        queryId: String, rsm: RSM.Query, deadline: Date
    ) async throws -> MessageArchiveManagementModule.QueryResult {
        try await withCheckedThrowingContinuation { continuation in
            let pending = PendingQuery(continuation)
            mam.queryItems(version: version, componentJid: nil, query: form, queryId: queryId, rsm: rsm) { result in
                pending.finish(result.mapError { $0 })
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow)) {
                pending.finish(.failure(Failure.timedOut))
            }
        }
    }

    private final class PendingQuery: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<MessageArchiveManagementModule.QueryResult, Error>?

        init(_ continuation: CheckedContinuation<MessageArchiveManagementModule.QueryResult, Error>) {
            self.continuation = continuation
        }

        func finish(_ result: Result<MessageArchiveManagementModule.QueryResult, Error>) {
            let waiting = lock.withLock { () -> CheckedContinuation<MessageArchiveManagementModule.QueryResult, Error>? in
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(with: result)
        }
    }

    // MARK: Storing

    private func consume(_ stream: AsyncStream<Item>, interpreter: MessageInterpreter, messages: MintzoMessageModule) async {
        for await item in stream {
            // Anyone can claim to be a room, and the archive of the account holds no room history; groups are the app's.
            if item.message.type == "groupchat" { continue }
            for event in interpreter.interpret(item.message, origin: item.origin, roomNicknames: [:]) {
                guard case .message(let incoming, let acknowledgement) = event,
                    incoming.direction == .incoming, incoming.kind == .chat
                else { continue }
                await handle(incoming, acknowledgement: acknowledgement, messages: messages)
            }
        }
    }

    private func handle(_ incoming: IncomingMessage, acknowledgement: Acknowledgement?, messages: MintzoMessageModule) async {
        if incoming.isEncrypted || incoming.decryptionFailed { sawEncryptedContent = true }
        if incoming.decryptionFailed {
            // The service hands a message that is stored already on as unreadable; the store merges it. Storing a failed
            // copy would block the app from ever showing the text, so a real failure is only reported.
            if store.hasMessage(
                accountId: accountId, serverId: incoming.serverId, stanzaId: incoming.stanzaId, senderJid: incoming.senderJid)
            { return }
            if abs(incoming.sentAt.timeIntervalSinceNow) < Self.unreadableFreshness { news.append(Self.notice(for: incoming)) }
            return
        }
        do {
            guard case .inserted = try await store.ingest(incoming) else { return }
        } catch {
            log("Could not store a message: \(error.localizedDescription)")
            return
        }
        // The app finds these stored when it catches up, so it will not acknowledge them: that is up to this run.
        if let acknowledgement { await acknowledge(acknowledgement, with: messages) }
        if incoming.countsAsUnread { news.append(Self.notice(for: incoming)) }
    }

    private static func notice(for incoming: IncomingMessage) -> IncomingNotice {
        IncomingNotice(
            conversationJid: incoming.conversationJid, body: incoming.body, isUnreadable: incoming.decryptionFailed,
            senderNick: incoming.senderNick,
            attachmentKind: incoming.attachments.first.map { AttachmentKind(mimeType: $0.mimeType, fileName: $0.fileName) })
    }

    /// Receipts and markers go only to contacts who may see our presence; anyone else could use them to probe us.
    private func acknowledge(_ acknowledgement: Acknowledgement, with messages: MintzoMessageModule) async {
        guard let contact = try? await store.contact(accountId: accountId, jid: acknowledgement.peer),
            contact.subscription == .from || contact.subscription == .both
        else { return }
        do {
            switch acknowledgement.kind {
            case .deliveryReceipt:
                try await messages.sendReceipt(to: acknowledgement.peer, forMessage: acknowledgement.stanzaId)
            case .chatMarker:
                try await messages.sendMarker(.received, to: acknowledgement.peer, forMessage: acknowledgement.stanzaId)
            }
        } catch {
            log("Could not send an acknowledgement: \(error.localizedDescription)")
        }
    }
}
