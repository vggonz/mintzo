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
        public var stats: Stats

        /// Whether the run came across something a push is about, even if there is nothing to alert: a message of a
        /// muted chat, a correction, a call, a note the user sent to themselves. A push for which it finds none may be
        /// ahead of the archive.
        ///
        /// A muted group the archive of which cannot be read counts too, by elimination: the run ends without error only
        /// when the account's archive and every group that is not muted were read, and that after the archive was asked
        /// again for the time the retries allow. A message that is later than that in the archive is lost to the alert
        /// (the app still shows it when it is opened); the alternative is an alert for every push about a muted group.
        ///
        /// A muted group the resumed session holds something for counts without being read: the server queued it for
        /// the phone, which is what the push is about.
        public var explainsPush: Bool {
            !notices.isEmpty || call != nil || stats.stored > 0 || stats.recentCallSignals > 0 || stats.ownNotes > 0
                || stats.mutedGroupsUnreadable > 0 || stats.mutedHinted > 0
        }
    }

    /// What a run looked at, as counts only (it goes into the log; nothing here is text of a message).
    public struct Stats: Sendable, Equatable, CustomStringConvertible {
        /// Items of the account archive the last query handed over.
        public var archiveItems = 0
        /// Incoming messages this run stored or corrected, and reactions of others it changed, whether they are worth
        /// an alert or not.
        public var stored = 0
        /// Incoming messages that were stored already (by the app, or an earlier run); a retry counts them again.
        public var known = 0
        /// Call messages from the last minutes among the archive items.
        public var recentCallSignals = 0
        /// Notes the user sent to themselves a moment ago, from this device or another; they are never alerted about,
        /// but the server pushes them like any other message. A retry counts them again.
        public var ownNotes = 0
        public var rooms = 0
        /// Muted groups that refused to let their archive be read (the account has no standing in them).
        public var mutedGroupsUnreadable = 0
        /// How many times the archive was asked again, on the same connection, for lack of an explanation.
        public var retries = 0
        /// Whether the app's session was taken up, to learn from the server which chats have something waiting.
        public var resumed = false
        /// The chats and groups the resumed session held something for; the ones the groups to read were chosen from.
        public var hintedChats = 0
        public var hintedGroups = 0
        /// Muted groups among them: they are not read, and count as the explanation of the push.
        public var mutedHinted = 0

        public var description: String {
            let base =
                "archive \(archiveItems), stored \(stored), known \(known), calls \(recentCallSignals), own \(ownNotes), "
                + "groups \(rooms), muted unreadable \(mutedGroupsUnreadable), retries \(retries)"
            guard resumed else { return base + ", no resumption" }
            return base + ", resumed (chats \(hintedChats), groups \(hintedGroups), muted \(mutedHinted))"
        }
    }

    private struct Item: Sendable {
        let message: InboundMessage
        let origin: MessageOrigin
    }

    /// The call messages of the archive, in the order they were archived, and how many of them are recent. They are
    /// read on Martin's queue.
    private final class CallWatch: @unchecked Sendable {
        private let lock = NSLock()
        private var tracker: CallProposalTracker
        private var recent = 0
        /// A call push comes within seconds of the proposal; older call messages explain nothing.
        private static let recentWindow: TimeInterval = 30

        init(me: MintzoCore.JID) { tracker = CallProposalTracker(me: me) }

        func record(_ signal: CallSignal, from: MintzoCore.JID?, at: Date) {
            lock.withLock {
                tracker.record(signal, from: from, at: at)
                if abs(at.timeIntervalSinceNow) < Self.recentWindow { recent += 1 }
            }
        }

        func open() -> [CallProposalTracker.Proposal] { lock.withLock { tracker.open() } }

        /// Starts counting anew: every query hands over the same recent items again.
        func beginPass() { lock.withLock { recent = 0 } }

        var recentCount: Int { lock.withLock { recent } }
    }

    /// The items of the account archive one query handed over. Counted on Martin's queue.
    private final class ArchiveTally: @unchecked Sendable {
        private let lock = NSLock()
        private var items = 0

        func beginPass() { lock.withLock { items = 0 } }
        func note() { lock.withLock { items += 1 } }
        var count: Int { lock.withLock { items } }
    }

    /// The newest items asked from the archive. Receipts and markers are archived too, so it is more than the
    /// handful of messages worth showing.
    private static let pageSize = 30
    /// An unreadable message is never stored (see `handle`), so it would be reported again by every later run; only a
    /// recent one is news.
    private static let unreadableFreshness: TimeInterval = 180

    /// How many rooms are read in one run, the most recently active first.
    private static let maxRooms = 10
    /// How many of the app's rooms are looked through for the ones the resumed session holds something for.
    private static let maxHintedLookup = 500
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
    /// A note to oneself explains a push for this long: the server may hold a push back for some seconds when it sent
    /// another one shortly before.
    private static let ownNoteFreshness: TimeInterval = 45

    private let accountId: Int64
    private let jid: String
    private let password: String
    private let store: MintzoCore.ChatStore
    private let lockURL: URL
    /// Where the app notes how its session can be resumed; `nil` when there is none (no App Group), and the archives
    /// are read as if the app's session were not there.
    private let streamStateURL: URL?
    private let appInfo: XMPPAccountSession.AppInfo
    private let log: @Sendable (String) -> Void

    private var news: [(sentAt: Date, notice: IncomingNotice)] = []
    private var sawEncryptedContent = false
    /// Some room could not be read to the end.
    private var isIncomplete = false
    /// Incoming messages this run stored or corrected, and those that were stored already.
    private var stored = 0
    private var known = 0
    private var ownNotes = 0
    private var roomsRead = 0
    /// The muted groups that did not let their archive be read, by address.
    private var mutedGroupsUnreadable: Set<String> = []
    /// The muted groups the resumed session holds something for, by address.
    private var mutedHinted: Set<String> = []
    private var retries = 0

    public init(
        accountId: Int64, jid: String, password: String, store: MintzoCore.ChatStore, lockURL: URL,
        streamStateURL: URL? = nil, appInfo: XMPPAccountSession.AppInfo, log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.accountId = accountId
        self.jid = jid
        self.password = password
        self.store = store
        self.lockURL = lockURL
        self.streamStateURL = streamStateURL
        self.appInfo = appInfo
        self.log = log
    }

    /// The new messages of one-to-one chats and of rooms, oldest first. When something went wrong after some messages
    /// were stored those are returned anyway: the app will not announce them again.
    ///
    /// A call proposal that is still ringing is handed to `onCall` as soon as it is found, before anything else is
    /// read: the phone should ring while the caller is still waiting. `onCall` says whether it took the call on.
    ///
    /// A push can come ahead of the archive. While the run has found nothing that explains it, the archive is asked
    /// again on the same connection after each of `retryDelays` seconds (as long as the deadline leaves room).
    public func run(
        timeout: TimeInterval = 20, retryDelays: [TimeInterval] = [], onCall: (@Sendable (PushCall) async -> Bool)? = nil
    ) async throws -> Outcome {
        let deadline = Date().addingTimeInterval(timeout)
        guard try await store.archiveAnchor(accountId: accountId) != nil else { throw Failure.notSynced }
        let lock = ProcessLock(url: lockURL)
        guard await lock.acquire(timeout: min(10, timeout / 2)) else { throw Failure.busy }
        defer { lock.release() }

        let (client, selector) = MinimalSession.makeClient(jid: jid, password: password, log: log)
        let domain = BareJID(jid).domain
        let resumption = makeResumption()

        // Encrypted room messages name their sender by nickname only; what the app learned about who is who is needed.
        let directory = RoomDirectory(store: store, accountId: accountId)
        await directory.loadStored()
        let omemo = OMEMOService(
            accountId: accountId, ownJid: OMEMOAddress.bare(jid), chat: store, directory: directory,
            processLock: lock, holdsProcessLock: true)
        omemo?.setLog(log)
        let (stream, continuation) = AsyncStream<Item>.makeStream()
        let messageModule = MintzoMessageModule(omemo: omemo, ignoresLiveRooms: true) { message, origin in
            continuation.yield(Item(message: message, origin: origin))
        }
        Self.register(on: client, omemo: omemo, messages: messageModule, appInfo: appInfo, resumption: resumption?.module)

        let me = MintzoCore.JID(jid) ?? MintzoCore.JID(local: nil, domain: domain)!
        let interpreter = MessageInterpreter(accountId: accountId, me: me)
        let consumer = Task { await self.consume(stream, interpreter: interpreter, messages: messageModule) }
        let callWatch = CallWatch(me: me)
        let archiveTally = ArchiveTally()

        var failure: Error?
        var call: PushCall?
        var callHandled = false
        var hintedChats = 0
        var hintedGroups = 0
        // Nothing found yet that a push could be about.
        func isUnexplained() -> Bool {
            news.isEmpty && stored == 0 && call == nil && callWatch.recentCount == 0 && ownNotes == 0
                && mutedHinted.isEmpty
        }
        do {
            try await connect(client, selector: selector, deadline: min(deadline, Date().addingTimeInterval(15)))
            let replayed = await readReplay(resumption)
            var firstPass = true
            var pendingDelays = retryDelays[...]
            while true {
                callWatch.beginPass()
                archiveTally.beginPass()
                try await fetchNewest(
                    client, me: me.bareString, omemo: omemo, continuation: continuation, calls: callWatch,
                    tally: archiveTally, announcesSync: firstPass, deadline: deadline)
                firstPass = false
                if call == nil {
                    call = await ringingCall(callWatch)
                    if let call, let onCall { callHandled = await onCall(call) }
                }
                // A phone that is ringing leaves the rooms to the app, which is about to start.
                if !callHandled {
                    // A message that came while the run waited is among what the session holds, so it is asked each pass.
                    var hints: PushHints?
                    if replayed, let held = resumption?.module.hints, !held.isEmpty {
                        hints = held
                        hintedChats = held.chats.count
                        hintedGroups = held.rooms.count
                    }
                    await catchUpRooms(
                        client, interpreter: interpreter, omemo: omemo, deadline: deadline, hints: hints,
                        isUnexplained: isUnexplained)
                }
                // What was just read may still be decrypted or stored, so the wait comes before the check.
                guard let delay = pendingDelays.first, isUnexplained(), Date().addingTimeInterval(delay + 3) < deadline
                else { break }
                pendingDelays = pendingDelays.dropFirst()
                try await Task.sleep(for: .seconds(delay))
                guard isUnexplained() else { break }
                retries += 1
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
        // A record the server no longer honours is of no use to the next run either.
        if let resumption, resumption.module.outcome == .failed {
            resumption.store.clear(ifMatching: resumption.module.record)
        }

        if news.isEmpty, call == nil {
            if let failure { throw failure }
            if isIncomplete { throw Failure.incomplete }
        }
        // Messages of several conversations come in the order they were read, not the order they were written.
        let notices = news.enumerated()
            .sorted { ($0.element.sentAt, $0.offset) < ($1.element.sentAt, $1.offset) }
            .map { $0.element.notice }
        var stats = Stats(
            archiveItems: archiveTally.count, stored: stored, known: known, recentCallSignals: callWatch.recentCount,
            ownNotes: ownNotes, rooms: roomsRead, mutedGroupsUnreadable: mutedGroupsUnreadable.count, retries: retries)
        stats.resumed = resumption?.module.outcome == .resumed
        stats.hintedChats = hintedChats
        stats.hintedGroups = hintedGroups
        stats.mutedHinted = mutedHinted.count
        return Outcome(notices: notices, call: call, callHandled: callHandled, stats: stats)
    }

    // MARK: Resumption

    /// The app's session, to be taken up, when the app has left one asleep on the server.
    private struct Resumption {
        let store: StreamResumptionStore
        let module: ExtensionStreamManagement
    }

    /// The server hands over what it holds for the phone within moments of the resumption; a session that does not
    /// answer within this time is not relied on.
    private static let replayTimeout: TimeInterval = 3

    private func makeResumption() -> Resumption? {
        guard let streamStateURL else { return nil }
        let store = StreamResumptionStore(url: streamStateURL)
        guard let record = store.load(), record.isResumable else { return nil }
        return Resumption(store: store, module: ExtensionStreamManagement(record: record))
    }

    /// Whether the app's session was taken up and the server has handed over all it holds for the phone. If not, the
    /// archives are read as they always were.
    private func readReplay(_ resumption: Resumption?) async -> Bool {
        guard let resumption else { return false }
        switch resumption.module.outcome {
        case .resumed:
            guard await resumption.module.syncReplay(timeout: Self.replayTimeout) else {
                log("The app's session did not finish handing over what it holds")
                return false
            }
            return true
        case .failed:
            log("The server no longer holds the app's session")
            return false
        case .pending:
            log("The app's session was not taken up")
            return false
        }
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
        on client: XMPPClient, omemo: OMEMOService?, messages: MintzoMessageModule, appInfo: XMPPAccountSession.AppInfo,
        resumption: ExtensionStreamManagement?
    ) {
        MinimalSession.registerCore(on: client, appInfo: appInfo, resumption: resumption)
        // The archive and OMEMO learn what the server supports from service discovery and publish through PEP.
        let modules = client.modulesManager
        modules.register(MessageArchiveManagementModule())
        modules.register(PubSubModule())
        if let omemo { modules.register(omemo.module) }
        modules.register(messages)
    }

    private func connect(_ client: XMPPClient, selector: EndpointSelector, deadline: Date) async throws {
        do {
            try await MinimalSession.connect(client, selector: selector, deadline: deadline)
        } catch let error as MinimalSession.ConnectError {
            throw Failure.connection(error.failure)
        }
    }

    // MARK: Archive

    private func fetchNewest(
        _ client: XMPPClient, me: String, omemo: OMEMOService?, continuation: AsyncStream<Item>.Continuation,
        calls: CallWatch, tally: ArchiveTally, announcesSync: Bool, deadline: Date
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
            mam: mam, queryId: queryId, source: me.lowercased(), omemo: omemo, calls: calls, tally: tally,
            continuation: continuation)
        defer { subscription.cancel() }
        // While history is replayed OMEMO postpones key replacement and session repair until the end (asking again
        // does not restart that, as it would forget what was postponed).
        if announcesSync { omemo?.archiveSyncStarted() }
        // No cursor: the app's own position in the archive stays where it is, so it still reads all of it.
        _ = try await Self.runQuery(
            mam: mam, version: version, form: MAMQueryForm(version: version), queryId: queryId,
            rsm: RSM.Query(lastItems: Self.pageSize), deadline: deadline)
    }

    /// Runs on Martin's queue, hence not tied to the main actor.
    private nonisolated static func subscribe(
        mam: MessageArchiveManagementModule, queryId: String, source: String, omemo: OMEMOService?, calls: CallWatch,
        tally: ArchiveTally, continuation: AsyncStream<Item>.Continuation
    ) -> AnyCancellable {
        mam.archivedMessagesPublisher.sink { received in
            guard received.query.id == queryId, received.source.description.lowercased() == source else { return }
            tally.note()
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
            let gate = OnceGate()
            mam.queryItems(version: version, componentJid: component, query: form, queryId: queryId, rsm: rsm) { result in
                if gate.claim() { continuation.resume(with: result) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow)) {
                if gate.claim() { continuation.resume(throwing: Failure.timedOut) }
            }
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
    ///
    /// Muted rooms come last and are read only while nothing explains the push yet: what they say is not shown, but a push
    /// about one of them has to be recognised as such, or it would turn into a generic alert. What is stored from them
    /// is what the app would have stored.
    ///
    /// When the app's session was resumed and holds something for some rooms, those are the rooms the push can be
    /// about, and only the ones that are not muted are read: a muted one that is among them explains the push as it is.
    /// The other rooms have nothing waiting, so asking them would only take the time of the run (and fail for the ones
    /// that refuse the account).
    private func catchUpRooms(
        _ client: XMPPClient, interpreter: MessageInterpreter, omemo: OMEMOService?, deadline: Date,
        hints: PushHints?, isUnexplained: () -> Bool
    ) async {
        var rooms: [PushRoom]
        do {
            rooms = try await store.roomsForPushCatchUp(
                accountId: accountId, limit: hints == nil ? Self.maxRooms + 1 : Self.maxHintedLookup)
        } catch {
            log("Could not list the groups: \(error.localizedDescription)")
            isIncomplete = true
            return
        }
        if let hints {
            let plan = hints.plan(for: rooms)
            mutedHinted = Set(plan.muted.map { $0.jid.lowercased() })
            rooms = plan.read
            if rooms.count > Self.maxRooms {
                isIncomplete = true
                rooms.removeLast(rooms.count - Self.maxRooms)
            }
        } else if rooms.count > Self.maxRooms {
            // The room left out is the last one, so a muted one means every other room is read.
            if rooms.last?.isMuted == false || isUnexplained() { isIncomplete = true }
            rooms.removeLast()
        }
        guard !rooms.isEmpty else { return }
        roomsRead = 0
        let mam = client.module(.mam)
        guard let version = mam.availableVersions.first else { return }

        for room in rooms {
            if room.isMuted, !isUnexplained() { return }
            // Keep a second for the rest of the run.
            guard Date() < deadline.addingTimeInterval(-1) else {
                isIncomplete = true
                return
            }
            roomsRead += 1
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
                if room.isMuted, (error as? XMPPError)?.errorCondition == .forbidden {
                    // The account has no standing in this group, so its archive is closed to it. Nothing is shown for a
                    // muted group, and the app has no more way of reading it than this run has.
                    mutedGroupsUnreadable.insert(room.jid.lowercased())
                    log("The archive of a muted group could not be read: \(Self.describe(error))")
                    return
                }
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
                    guard await storeRoomMessage(incoming, ownNickname: room.nickname) else { return false }
                case .reactions(let jid, let target, let sender, let emojis, let date, let nick):
                    do {
                        let update = try await store.applyIncomingReactions(
                            accountId: accountId, conversationJid: jid, target: target, senderKey: sender, emojis: emojis, at: date)
                        noteReaction(update, conversationJid: jid, senderKey: sender, senderNick: nick, at: date)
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
    private func storeRoomMessage(_ incoming: IncomingMessage, ownNickname: String) async -> Bool {
        if incoming.isEncrypted || incoming.decryptionFailed { sawEncryptedContent = true }
        let isFresh = abs(incoming.sentAt.timeIntervalSinceNow) < Self.roomNewsWindow
        if incoming.decryptionFailed {
            // What is stored already comes back as unreadable. Anything else may be readable to the app later, so it is
            // not stored, and nothing after it is either: the app would carry on after it and never show it.
            if store.hasMessage(
                accountId: accountId, serverId: incoming.serverId, stanzaId: incoming.stanzaId, senderJid: incoming.senderJid)
            { return true }
            isIncomplete = true
            if incoming.direction == .incoming, isFresh { await report(incoming, ownNickname: ownNickname) }
            return false
        }
        do {
            let result = try await store.ingest(incoming)
            switch result {
            case .inserted:
                if incoming.direction == .incoming { stored += 1 }
                if incoming.direction == .incoming, incoming.countsAsUnread, isFresh {
                    await report(incoming, ownNickname: ownNickname)
                }
            case .corrected:
                if incoming.direction == .incoming { stored += 1 }
            case .merged, .duplicate:
                if incoming.direction == .incoming { known += 1 }
            }
            return true
        } catch {
            log("Could not store a message: \(error.localizedDescription)")
            isIncomplete = true
            return false
        }
    }

    /// `ownNickname` is ours in the room the message is from, `nil` for a one-to-one chat.
    private func report(_ incoming: IncomingMessage, ownNickname: String? = nil) async {
        // Failing to tell what the message is must not lose its alert.
        let traits = (try? await store.noticeTraits(of: incoming, ownNickname: ownNickname)) ?? NoticeTraits()
        news.append((incoming.sentAt, Self.notice(for: incoming, traits: traits)))
    }

    /// Counts a change somebody else made to the reactions of a message, and reports it when it is a reaction to a
    /// message of ours that was made a moment ago. What a run reads again (the newest items of the archive come with
    /// every push) is not a change, so it is reported once.
    private func noteReaction(
        _ update: ReactionUpdate, conversationJid: String, senderKey: String, senderNick: String?, at date: Date
    ) {
        guard update.changed, senderKey != (MintzoCore.JID(jid)?.bareString ?? jid) else { return }
        stored += 1
        guard !update.added.isEmpty, let own = update.ownMessage, abs(date.timeIntervalSinceNow) < Self.roomNewsWindow
        else { return }
        news.append((date, IncomingNotice(
            conversationJid: conversationJid, body: own.body, isUnreadable: false, senderNick: senderNick,
            attachmentKind: own.attachmentKind, reactedEmojis: update.added)))
    }

    /// What goes into the log: the kind of failure, never anything the server or a person wrote.
    private static func describe(_ error: Error) -> String {
        if let error = error as? XMPPError { return error.errorCondition.rawValue }
        return error is Failure ? "no answer" : "failed"
    }

    // MARK: Storing

    private func consume(_ stream: AsyncStream<Item>, interpreter: MessageInterpreter, messages: MintzoMessageModule) async {
        let ownJid = (MintzoCore.JID(jid)?.bareString ?? jid).lowercased()
        for await item in stream {
            // Anyone can claim to be a room, and the archive of the account holds no room history; groups are the app's.
            if item.message.type == "groupchat" { continue }
            for event in interpreter.interpret(item.message, origin: item.origin, roomNicknames: [:]) {
                if case .reactions(let jid, let target, let sender, let emojis, let date, let nick) = event {
                    // The archive holds the reaction until it ages out, and a run reads the newest items every time:
                    // what the store has already seen is no change.
                    do {
                        let update = try await store.applyIncomingReactions(
                            accountId: accountId, conversationJid: jid, target: target, senderKey: sender, emojis: emojis, at: date)
                        noteReaction(update, conversationJid: jid, senderKey: sender, senderNick: nick, at: date)
                    } catch {
                        log("Could not store a reaction: \(error.localizedDescription)")
                    }
                    continue
                }
                guard case .message(let incoming, let acknowledgement) = event else { continue }
                // Not stored here (the app reads them when it starts), but a push for one is no mystery.
                if incoming.direction == .outgoing, incoming.conversationJid.lowercased() == ownJid,
                    abs(incoming.sentAt.timeIntervalSinceNow) < Self.ownNoteFreshness
                {
                    ownNotes += 1
                    continue
                }
                guard incoming.direction == .incoming, incoming.kind == .chat else { continue }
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
            {
                known += 1
                return
            }
            if abs(incoming.sentAt.timeIntervalSinceNow) < Self.unreadableFreshness { await report(incoming) }
            return
        }
        let result: IngestResult
        do {
            result = try await store.ingest(incoming)
        } catch {
            log("Could not store a message: \(error.localizedDescription)")
            return
        }
        switch result {
        case .corrected:
            stored += 1
            return
        case .merged, .duplicate:
            known += 1
            return
        case .inserted:
            stored += 1
        }
        // The app finds these stored when it catches up, so it will not acknowledge them: that is up to this run.
        if let acknowledgement { await acknowledge(acknowledgement, with: messages) }
        if incoming.countsAsUnread { await report(incoming) }
    }

    private static func notice(for incoming: IncomingMessage, traits: NoticeTraits) -> IncomingNotice {
        IncomingNotice(
            conversationJid: incoming.conversationJid, body: incoming.body, isUnreadable: incoming.decryptionFailed,
            senderNick: incoming.senderNick,
            attachmentKind: incoming.attachments.first.map { AttachmentKind(mimeType: $0.mimeType, fileName: $0.fileName) },
            traits: traits)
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
