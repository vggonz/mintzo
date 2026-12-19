import Combine
import Foundation
import Martin
import MintzoCore

/// What the notification extension does when a push arrives while the app is not running: signs in with a minimal
/// session (no presence, so the server keeps routing messages to the archive), reads the newest messages of the
/// account archive (XEP-0313) and of the rooms the app is in, decrypts and stores what is new, and reports it so the
/// alert can say what was written.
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
        /// Nothing new was found, but some group could not be read to the end, so that proves nothing.
        case incomplete

        public var description: String {
            switch self {
            case .notSynced: return "the app has not synced yet"
            case .busy: return "another process is using the keys"
            case .connection(let failure): return "connection failed (\(failure))"
            case .noArchive: return "the server has no message archive"
            case .timedOut: return "ran out of time"
            case .incomplete: return "some groups could not be read"
            }
        }
    }

    public struct Outcome: Sendable {
        /// The new messages of one-to-one chats and of rooms, oldest first.
        public var notices: [IncomingNotice]
        /// A call that is ringing for the user (from a contact, proposed a moment ago, not answered or taken back).
        public var call: PushCall?
        /// Whether `onCall` took the call on (the phone will ring), so no alert is needed for it.
        public var callHandled: Bool
    }

    private struct Item: Sendable {
        let message: InboundMessage
        let origin: MessageOrigin
    }

    /// The call messages of the archive, in the order they were archived. They are read on Martin's queue.
    private final class CallWatch: @unchecked Sendable {
        private let lock = NSLock()
        private var tracker: CallProposalTracker

        init(me: MintzoCore.JID) { tracker = CallProposalTracker(me: me) }

        func record(_ signal: CallSignal, from: MintzoCore.JID?, at: Date) {
            lock.withLock { tracker.record(signal, from: from, at: at) }
        }

        func open() -> [CallProposalTracker.Proposal] { lock.withLock { tracker.open() } }
    }

    /// The newest items asked from the archive. Receipts and markers are archived too, so it is more than the
    /// handful of messages worth showing.
    private static let pageSize = 30
    /// An unreadable message is never stored (see `handle`), so it would be reported again by every later run; only a
    /// recent one is news.
    private static let unreadableFreshness: TimeInterval = 180

    /// How many rooms are read in one run, the most recently active first.
    private static let maxRooms = 10
    /// Messages per request to a room, and how many requests one room gets. A room that has more waiting than this
    /// leaves the rest to the app.
    private static let roomPageSize = 30
    private static let maxRoomPages = 3
    /// What is asked from a room the app has stored nothing of yet: only the very latest can be news.
    private static let firstRoomItems = 3
    /// A room that does not answer must not use up the time of the others.
    private static let roomQueryTimeout: TimeInterval = 5
    /// Older messages of a room are stored all the same (the app carries on after the newest one), but they are not
    /// worth an alert.
    private static let roomNewsWindow: TimeInterval = 600

    private let accountId: Int64
    private let jid: String
    private let password: String
    private let store: MintzoCore.ChatStore
    private let lockURL: URL
    private let appInfo: XMPPAccountSession.AppInfo
    private let log: @Sendable (String) -> Void

    private var news: [(sentAt: Date, notice: IncomingNotice)] = []
    private var sawEncryptedContent = false
    /// Some room could not be read to the end.
    private var isIncomplete = false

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

    /// The new messages of one-to-one chats and of rooms, oldest first. When something went wrong after some messages
    /// were stored those are returned anyway: the app will not announce them again.
    ///
    /// A call proposal that is still ringing is handed to `onCall` as soon as it is found, before anything else is
    /// read: the phone should ring while the caller is still waiting. `onCall` says whether it took the call on.
    public func run(timeout: TimeInterval = 20, onCall: (@Sendable (PushCall) async -> Bool)? = nil) async throws -> Outcome {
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

        // Encrypted room messages name their sender by nickname only; what the app learned about who is who is needed.
        let directory = RoomDirectory(store: store, accountId: accountId)
        await directory.loadStored()
        let omemo = OMEMOService(
            accountId: accountId, ownJid: OMEMOAddress.bare(jid), chat: store, directory: directory,
            processLock: lock, holdsProcessLock: true)
        let (stream, continuation) = AsyncStream<Item>.makeStream()
        let messageModule = MintzoMessageModule(omemo: omemo, ignoresLiveRooms: true) { message, origin in
            continuation.yield(Item(message: message, origin: origin))
        }
        Self.register(on: client, omemo: omemo, messages: messageModule, appInfo: appInfo)

        let me = MintzoCore.JID(jid) ?? MintzoCore.JID(local: nil, domain: domain)!
        let interpreter = MessageInterpreter(accountId: accountId, me: me)
        let consumer = Task { await self.consume(stream, interpreter: interpreter, messages: messageModule) }
        let callWatch = CallWatch(me: me)

        var failure: Error?
        var call: PushCall?
        var callHandled = false
        do {
            try await connect(client, selector: selector, deadline: min(deadline, Date().addingTimeInterval(15)))
            try await fetchNewest(
                client, me: me.bareString, omemo: omemo, continuation: continuation, calls: callWatch, deadline: deadline)
            call = await ringingCall(callWatch)
            if let call, let onCall { callHandled = await onCall(call) }
            // A phone that is ringing leaves the rooms to the app, which is about to start.
            if !callHandled {
                await catchUpRooms(client, interpreter: interpreter, omemo: omemo, deadline: deadline)
            }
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

        if news.isEmpty, call == nil {
            if let failure { throw failure }
            if isIncomplete { throw Failure.incomplete }
        }
        // Messages of several conversations come in the order they were read, not the order they were written.
        let notices = news.enumerated()
            .sorted { ($0.element.sentAt, $0.offset) < ($1.element.sentAt, $1.offset) }
            .map { $0.element.notice }
        return Outcome(notices: notices, call: call, callHandled: callHandled)
    }

    /// The newest proposal that is still open and comes from someone the user has a contact with. Anyone else can
    /// write, but must not make the phone ring.
    private func ringingCall(_ watch: CallWatch) async -> PushCall? {
        for proposal in watch.open() {
            if let contact = try? await store.contact(accountId: accountId, jid: proposal.peer), contact.isTrusted {
                return PushCall(proposal: proposal, account: MintzoCore.JID(jid)?.bareString ?? jid)
            }
        }
        return nil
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
        _ client: XMPPClient, me: String, omemo: OMEMOService?, continuation: AsyncStream<Item>.Continuation,
        calls: CallWatch, deadline: Date
    ) async throws {
        let mam = client.module(.mam)
        // Service discovery runs right after the stream is ready.
        while !mam.isAvailable {
            guard Date() < deadline else { throw Failure.timedOut }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let version = mam.availableVersions.first else { throw Failure.noArchive }

        let queryId = UUID().uuidString
        let subscription = Self.subscribe(
            mam: mam, queryId: queryId, source: me.lowercased(), omemo: omemo, calls: calls, continuation: continuation)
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
        mam: MessageArchiveManagementModule, queryId: String, source: String, omemo: OMEMOService?, calls: CallWatch,
        continuation: AsyncStream<Item>.Continuation
    ) -> AnyCancellable {
        mam.archivedMessagesPublisher.sink { received in
            guard received.query.id == queryId, received.source.description.lowercased() == source else { return }
            // Room messages are read from the room's own archive (below); decrypting one here would use up its key.
            guard received.message.type != .groupchat else { return }
            if let signal = MintzoMessageModule.callSignal(in: received.message) {
                calls.record(signal, from: received.message.from.flatMap { MintzoCore.JID($0.description) }, at: received.timestamp)
            }
            let origin = MessageOrigin.archive(id: received.messageId, timestamp: received.timestamp, isCatchUp: true)
            MintzoMessageModule.deliver(received.message, origin: origin, omemo: omemo) { message, origin in
                continuation.yield(Item(message: message, origin: origin))
            }
        }
    }

    /// Martin calls the completion handler on its own queue, and not at all when the connection is lost: the deadline
    /// ends the wait either way. `component` is the room whose archive is read, or `nil` for the account's own.
    private nonisolated static func runQuery(
        mam: MessageArchiveManagementModule, version: MessageArchiveManagementModule.Version, component: Martin.JID? = nil,
        form: MAMQueryForm, queryId: String, rsm: RSM.Query, deadline: Date
    ) async throws -> MessageArchiveManagementModule.QueryResult {
        try await withCheckedThrowingContinuation { continuation in
            let pending = PendingQuery(continuation)
            mam.queryItems(version: version, componentJid: component, query: form, queryId: queryId, rsm: rsm) { result in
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

    // MARK: Rooms

    /// A message of a room's archive, kept until the whole page is in.
    private struct ArchivedItem: @unchecked Sendable {
        let message: Martin.Message
        let id: String
        let timestamp: Date
    }

    private final class RoomPage: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [ArchivedItem] = []

        func append(_ item: ArchivedItem) { lock.withLock { items.append(item) } }

        func take() -> [ArchivedItem] {
            lock.withLock { () -> [ArchivedItem] in
                defer { items = [] }
                return items
            }
        }
    }

    /// Hands the result of `MintzoMessageModule.deliver` (which is synchronous) back to the caller.
    private final class Decoded: @unchecked Sendable {
        var message: InboundMessage?
    }

    /// Reads what the rooms the app is in have said since the app last looked. A room is asked for its archive
    /// without joining it: joining would show us as present and take longer than the extension can spare.
    ///
    /// The app carries on with a room from the newest message it has stored, so what is stored here has to be
    /// everything up to some point, with no gaps: a room's messages are handled in its order, and the first one that
    /// cannot be stored (one that cannot be decrypted yet) stops that room and leaves the rest to the app.
    private func catchUpRooms(
        _ client: XMPPClient, interpreter: MessageInterpreter, omemo: OMEMOService?, deadline: Date
    ) async {
        var rooms: [PushRoom]
        do {
            rooms = try await store.roomsForPushCatchUp(accountId: accountId, limit: Self.maxRooms + 1)
        } catch {
            log("Could not list the groups: \(error.localizedDescription)")
            isIncomplete = true
            return
        }
        if rooms.count > Self.maxRooms {
            isIncomplete = true
            rooms.removeLast()
        }
        guard !rooms.isEmpty else { return }
        let mam = client.module(.mam)
        guard let version = mam.availableVersions.first else { return }

        for room in rooms {
            // Keep a second for the rest of the run.
            guard Date() < deadline.addingTimeInterval(-1) else {
                isIncomplete = true
                return
            }
            await catchUp(room, mam: mam, version: version, interpreter: interpreter, omemo: omemo, deadline: deadline)
        }
    }

    private func catchUp(
        _ room: PushRoom, mam: MessageArchiveManagementModule, version: MessageArchiveManagementModule.Version,
        interpreter: MessageInterpreter, omemo: OMEMOService?, deadline: Date
    ) async {
        var cursor = room.cursor
        // With nothing stored there is no position to carry on from; only what was said a moment ago can be news. Older
        // messages are dropped before they are decrypted, as a decrypted message has to be stored.
        let notBefore = cursor == nil ? Date().addingTimeInterval(-Self.unreadableFreshness) : nil
        let page = RoomPage()
        for _ in 0..<Self.maxRoomPages {
            let queryId = UUID().uuidString
            let subscription = Self.subscribe(
                mam: mam, queryId: queryId, room: room.jid.lowercased(), notBefore: notBefore, page: page)
            let rsm = cursor.map { RSM.Query(after: $0, max: Self.roomPageSize) } ?? RSM.Query(lastItems: Self.firstRoomItems)
            let result: MessageArchiveManagementModule.QueryResult
            do {
                result = try await Self.runQuery(
                    mam: mam, version: version, component: Martin.JID(room.jid), form: MAMQueryForm(version: version),
                    queryId: queryId, rsm: rsm, deadline: min(deadline, Date().addingTimeInterval(Self.roomQueryTimeout)))
                subscription.cancel()
            } catch {
                subscription.cancel()
                // The room keeps no archive, does not know our position, or did not answer: the app will have to look.
                isIncomplete = true
                log("The archive of a group could not be read: \(Self.describe(error))")
                return
            }
            guard await process(page.take(), in: room, interpreter: interpreter, omemo: omemo) else { return }
            if notBefore != nil || result.complete { return }
            guard let last = result.rsm?.last else { return }
            cursor = last
        }
        // More is waiting than one run reads; the app reads the rest.
        isIncomplete = true
    }

    /// Runs on Martin's queue, hence not tied to the main actor.
    private nonisolated static func subscribe(
        mam: MessageArchiveManagementModule, queryId: String, room: String, notBefore: Date?, page: RoomPage
    ) -> AnyCancellable {
        mam.archivedMessagesPublisher.sink { received in
            // Only the room that was asked is believed to speak for itself.
            guard received.query.id == queryId, received.source.description.lowercased() == room else { return }
            if let notBefore, received.timestamp < notBefore { return }
            page.append(ArchivedItem(message: received.message, id: received.messageId, timestamp: received.timestamp))
        }
    }

    /// Decrypts and stores one page of a room, in order. Returns whether all of it could be handled.
    private func process(
        _ items: [ArchivedItem], in room: PushRoom, interpreter: MessageInterpreter, omemo: OMEMOService?
    ) async -> Bool {
        let nicknames = [room.jid: room.nickname]
        for item in items {
            // Whatever the archive hands over under another room's name is not part of this room.
            guard item.message.from?.bareJid.description.lowercased() == room.jid.lowercased() else { continue }
            let origin = MessageOrigin.archive(id: item.id, timestamp: item.timestamp, isCatchUp: true)
            let decoded = Decoded()
            MintzoMessageModule.deliver(item.message, origin: origin, omemo: omemo) { message, _ in decoded.message = message }
            guard let message = decoded.message else { continue }
            for event in interpreter.interpret(message, origin: origin, roomNicknames: nicknames) {
                switch event {
                case .message(let incoming, _):
                    guard await storeRoomMessage(incoming) else { return false }
                case .reactions(let jid, let target, let sender, let emojis, let date):
                    do {
                        _ = try await store.applyReactions(
                            accountId: accountId, conversationJid: jid, target: target, senderKey: sender, emojis: emojis, at: date)
                    } catch {
                        log("Could not store a reaction: \(error.localizedDescription)")
                        isIncomplete = true
                        return false
                    }
                case .retraction(let jid, let target, let sender):
                    // Files of a message taken back are removed when the app next starts.
                    do {
                        _ = try await store.applyRetraction(
                            accountId: accountId, conversationJid: jid, targetId: target, senderJid: sender)
                    } catch {
                        log("Could not apply a retraction: \(error.localizedDescription)")
                        isIncomplete = true
                        return false
                    }
                default:
                    break
                }
            }
        }
        return true
    }

    /// Stores a message of a room (ours too, so the history has no hole) and reports it when it is news.
    private func storeRoomMessage(_ incoming: IncomingMessage) async -> Bool {
        if incoming.isEncrypted || incoming.decryptionFailed { sawEncryptedContent = true }
        let isFresh = abs(incoming.sentAt.timeIntervalSinceNow) < Self.roomNewsWindow
        if incoming.decryptionFailed {
            // What is stored already comes back as unreadable. Anything else may be readable to the app later, so it is
            // not stored, and nothing after it is either: the app would carry on after it and never show it.
            if store.hasMessage(
                accountId: accountId, serverId: incoming.serverId, stanzaId: incoming.stanzaId, senderJid: incoming.senderJid)
            { return true }
            isIncomplete = true
            if incoming.direction == .incoming, isFresh { report(incoming) }
            return false
        }
        do {
            let result = try await store.ingest(incoming)
            if case .inserted = result, incoming.direction == .incoming, incoming.countsAsUnread, isFresh { report(incoming) }
            return true
        } catch {
            log("Could not store a message: \(error.localizedDescription)")
            isIncomplete = true
            return false
        }
    }

    private func report(_ incoming: IncomingMessage) {
        news.append((incoming.sentAt, Self.notice(for: incoming)))
    }

    /// What goes into the log: the kind of failure, never anything the server or a person wrote.
    private static func describe(_ error: Error) -> String {
        if let error = error as? XMPPError { return error.errorCondition.rawValue }
        return error is Failure ? "no answer" : "failed"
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
            if abs(incoming.sentAt.timeIntervalSinceNow) < Self.unreadableFreshness { report(incoming) }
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
        if incoming.countsAsUnread { report(incoming) }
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
