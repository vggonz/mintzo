import Foundation
import Martin
import MintzoCore

/// What the share extension does once the user has picked a contact or a group: signs in with a minimal session (no
/// presence), uploads and sends what was shared, and hands over to the app whatever it could not finish.
///
/// For a group the session joins the room with the app's nickname (without asking for its history), sends, waits for
/// the room to send each message back (that is how a room confirms it), and leaves again. Anything that goes wrong on
/// the way (no record of the room, a nickname or password the room refuses, no answer in time) leaves the messages
/// queued for the app, which sends them once it is in the room.
///
/// Nothing is ever only in memory. Once the encryption choice is made, every message is written to the outbox as
/// `pending`; only then is anything uploaded or sent. A message is marked `sent` after the server has answered a ping
/// that followed it (the server handles a stream in order, so the answer proves the message arrived). Whatever is not
/// confirmed stays `pending`, and the app sends it the next time it runs. A message may therefore go out twice if the
/// extension is killed at the wrong moment; receivers drop the repeat, since it carries the same id.
///
/// The outbox lock is held for the whole run, so the app's own queue never sends the same row at the same time. The
/// lock that orders OMEMO against the app's decryption is held only while a message is encrypted.
@MainActor
public final class ShareSend {
    public enum Phase: Sendable, Equatable {
        case connecting
        case sending(done: Int, total: Int)
    }

    public struct Outcome: Sendable, Equatable {
        /// Messages the server confirmed.
        public var sent = 0
        /// Messages left in the outbox for the app.
        public var queued = 0
        /// Messages that can never be sent as they are (encryption or upload refused); the chat shows why.
        public var failed = 0
        public var omittedFiles = 0
        public var skippedLongText = false

        public var isComplete: Bool { queued == 0 && failed == 0 }
    }

    public enum Failure: Error, Sendable, Equatable {
        case conversationUnavailable
    }

    private struct Live {
        let client: XMPPClient
        let omemo: OMEMOService?
        let messages: MintzoMessageModule
        let transfer: FileTransfer
        let echoes: RoomEchoes
    }

    private struct Row {
        let stanzaId: String
        let sendsNow: Bool
    }

    /// A room this run has joined, and whether it can be encrypted for.
    private struct JoinedRoom {
        let room: RoomProtocol
        let muc: MucModule
        let support: OMEMOPeerStatus
    }

    private enum Recipients {
        case members([String])
        case failed(String)
        case later
    }

    private enum Confirmation {
        case confirmed
        case rejected
        case unconfirmed
    }

    private enum UploadResult {
        case uploaded(Attachment)
        case failed(String)
        case later
    }

    private enum WriteResult {
        case written
        case failed(String)
        case later
    }

    private let accountId: Int64
    private let jid: String
    private let password: String
    private let store: MintzoCore.ChatStore
    private let attachments: AttachmentFiles
    private let omemoLockURL: URL
    private let outboxLockURL: URL
    private let appInfo: XMPPAccountSession.AppInfo
    private let log: @Sendable (String) -> Void

    private static let connectBudget: TimeInterval = 15
    private static let lockTimeout: TimeInterval = 8
    private static let pingTimeout: TimeInterval = 6
    private static let echoTimeout: TimeInterval = 8
    private static let joinTimeout: TimeInterval = 20

    public init(
        accountId: Int64, jid: String, password: String, store: MintzoCore.ChatStore, attachments: AttachmentFiles,
        omemoLockURL: URL, outboxLockURL: URL, appInfo: XMPPAccountSession.AppInfo,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.accountId = accountId
        self.jid = jid
        self.password = password
        self.store = store
        self.attachments = attachments
        self.omemoLockURL = omemoLockURL
        self.outboxLockURL = outboxLockURL
        self.appInfo = appInfo
        self.log = log
    }

    /// Sends `content` to the contact or room `peer`. `onChange` is called whenever the database changed, so the app
    /// can refresh; `onPhase` reports progress. Throws only when the database cannot be used, and then nothing was queued.
    public func run(
        _ content: SharedContent, to peer: String, kind: ConversationKind = .chat, usesOMEMOByDefault: Bool,
        timeout: TimeInterval = 45, onChange: @escaping @Sendable () -> Void = {},
        onPhase: @escaping @Sendable (Phase) -> Void = { _ in }
    ) async throws -> Outcome {
        let deadline = Date().addingTimeInterval(timeout)
        let conversation = try await store.conversation(accountId: accountId, jid: peer, kind: kind)
        guard conversation.id != nil else { throw Failure.conversationUnavailable }
        var record: RoomRecord?
        if kind == .groupchat {
            do {
                record = try await store.room(accountId: accountId, jid: peer)
            } catch {
                log("Could not read the room before sending: \(error.localizedDescription)")
            }
        }
        let route = ShareRoute.route(kind: kind, room: record)

        // While the app flushes its own queue nothing is sent from here; the rows still go in, and the app reaches them.
        let outbox = ProcessLock(url: outboxLockURL)
        let ownsOutbox = await outbox.acquire(timeout: min(Self.lockTimeout, timeout / 4))
        defer { if ownsOutbox { outbox.release() } }

        var live: Live?
        if !ownsOutbox {
            log("The app is sending its queue; the share is left for it")
        } else if route == .queueOnly {
            log("The app has no record of this group; the share is left for it")
        } else {
            onPhase(.connecting)
            live = await connect(
                forRoom: kind == .groupchat, deadline: min(deadline, Date().addingTimeInterval(Self.connectBudget)))
        }

        let result: Result<Outcome, Error>
        do {
            result = .success(try await deliver(
                content, conversation: conversation, route: route, live: live, usesOMEMOByDefault: usesOMEMOByDefault,
                deadline: deadline, onChange: onChange, onPhase: onPhase))
        } catch {
            result = .failure(error)
        }
        if let client = live?.client {
            // The departure from a room has to leave before the stream is closed.
            if kind == .groupchat { try? await Task.sleep(for: .milliseconds(300)) }
            try? await client.disconnect(force: true)
        }
        return try result.get()
    }

    // MARK: Session

    private func connect(forRoom: Bool, deadline: Date) async -> Live? {
        let (client, selector) = MinimalSession.makeClient(jid: jid, password: password, log: log)
        let directory = RoomDirectory(store: store, accountId: accountId)
        // Decryption never happens here (the message module ignores everything that arrives), so no key lock is needed.
        let omemo = OMEMOService(
            accountId: accountId, ownJid: OMEMOAddress.bare(jid), chat: store, directory: directory)
        let echoes = RoomEchoes()
        let messages = MintzoMessageModule(omemo: omemo, ignoresLiveRooms: true, ignoresInbound: true, echoes: echoes) { _, _ in }

        MinimalSession.registerCore(on: client, appInfo: appInfo)
        let modules = client.modulesManager
        modules.register(PubSubModule())
        if let omemo { modules.register(omemo.module) }
        modules.register(PingModule())
        modules.register(HttpFileUploadModule())
        modules.register(messages)
        // Joining a room needs only this module: no presence is kept, and nothing arrives that the app has not seen.
        if forRoom { modules.register(MintzoMucModule(roomManager: RoomManagerBase(store: MintzoRoomStore()))) }

        do {
            try await MinimalSession.connect(client, selector: selector, deadline: deadline)
        } catch {
            log("The share could not connect: \(error)")
            return nil
        }
        return Live(
            client: client, omemo: omemo, messages: messages,
            transfer: FileTransfer(client: client, files: attachments), echoes: echoes)
    }

    // MARK: Delivery

    private func deliver(
        _ content: SharedContent, conversation: MintzoCore.Conversation, route: ShareRoute, live: Live?,
        usesOMEMOByDefault: Bool, deadline: Date,
        onChange: @escaping @Sendable () -> Void, onPhase: @escaping @Sendable (Phase) -> Void
    ) async throws -> Outcome {
        guard let conversationId = conversation.id else { throw Failure.conversationUnavailable }
        // A room says whether it can be encrypted for only when asked, so that comes before the choice.
        var support: OMEMOPeerStatus = .unknown
        if conversation.kind == .groupchat, let live {
            support = await roomSupport(of: conversation.jid, live: live, deadline: deadline)
        }
        let encrypted = await shouldEncrypt(
            conversation, live: live, usesByDefault: usesOMEMOByDefault, roomSupport: support)
        let plan = SharePlanner.plan(content, encrypted: encrypted)
        var outcome = Outcome(omittedFiles: plan.omittedFiles, skippedLongText: plan.skippedLongText)
        guard !plan.isEmpty else { return outcome }

        var rows: [Row] = []
        for message in plan.messages {
            let stanzaId = UUID().uuidString
            switch message.payload {
            case .file(let draft):
                _ = try await store.queueOutgoing(
                    accountId: accountId, conversationJid: conversation.jid, kind: conversation.kind, myJid: jid,
                    stanzaId: stanzaId, body: "", isEncrypted: encrypted, attachments: [draft])
            case .text(let text):
                _ = try await store.queueOutgoing(
                    accountId: accountId, conversationJid: conversation.jid, kind: conversation.kind, myJid: jid,
                    stanzaId: stanzaId, body: text, isEncrypted: encrypted)
            }
            rows.append(Row(stanzaId: stanzaId, sendsNow: message.sendsNow))
        }
        onChange()

        guard let live, rows.contains(where: \.sendsNow) else {
            outcome.queued = rows.count
            return outcome
        }
        // The keys must be published before anything can be encrypted; otherwise the app does it later.
        if encrypted {
            let ready = await live.omemo?.waitUntilReady(timeout: 5) ?? false
            if !ready {
                log("Encryption keys are not ready; the share is left for the app")
                outcome.queued = rows.count
                return outcome
            }
        }

        // The room is joined only now that nothing else stands in the way, and left again whatever happens next.
        var joined: JoinedRoom?
        if case .joinRoom(let nickname, let password) = route {
            joined = await join(
                conversation.jid, nickname: nickname, password: password, support: support, live: live, deadline: deadline)
            guard joined != nil else {
                outcome.queued = rows.count
                return outcome
            }
        }
        let room = joined
        defer { if let room { room.muc.leave(room: room.room) } }

        let ids = Set(rows.map(\.stanzaId))
        let pending = try await store.pendingOutgoingItems(accountId: accountId)
        var items: [String: OutgoingItem] = [:]
        for item in pending where ids.contains(item.message.stanzaId) { items[item.message.stanzaId] = item }

        // A run that takes too long is cancelled; whatever was not confirmed stays in the outbox.
        let sender = Task {
            await self.send(
                rows, items: items, conversationId: conversationId, encrypted: encrypted, live: live, room: room,
                deadline: deadline, onChange: onChange, onPhase: onPhase)
        }
        let timer = Task {
            guard (try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))) != nil else { return }
            sender.cancel()
        }
        let counts = await sender.value
        timer.cancel()

        outcome.sent = counts.sent
        outcome.failed = counts.failed
        outcome.queued = rows.count - counts.sent - counts.failed
        return outcome
    }

    /// The same decision the app makes, from the same rules. Without a connection, a contact whose keys cannot be
    /// looked up counts as encrypted: a message must not go out in the clear by accident.
    private func shouldEncrypt(
        _ conversation: MintzoCore.Conversation, live: Live?, usesByDefault: Bool, roomSupport: OMEMOPeerStatus
    ) async -> Bool {
        let supportsOMEMO = live.map { $0.omemo != nil } ?? true
        var peer: OMEMOPeerStatus?
        if EncryptionPolicy.needsPeerStatus(
            supportsOMEMO: supportsOMEMO, omemoEnabled: conversation.omemoEnabled,
            omemoPinned: conversation.omemoPinned, usesByDefault: usesByDefault)
        {
            if let omemo = live?.omemo {
                let isRoom = conversation.kind == .groupchat
                let status: OMEMOPeerStatus
                if isRoom { status = roomSupport } else { status = await omemo.status(of: conversation.jid) }
                if status == .available, let id = conversation.id {
                    _ = await omemo.waitUntilReady(timeout: 5)
                    do {
                        _ = try await store.enableOMEMOIfUndecided(conversationId: id, includingGroups: isRoom)
                    } catch {
                        log("Could not turn encryption on for a conversation: \(error.localizedDescription)")
                    }
                }
                peer = status
            } else {
                peer = .unknown
            }
        }
        return EncryptionPolicy.shouldEncrypt(
            supportsOMEMO: supportsOMEMO, omemoEnabled: conversation.omemoEnabled,
            omemoPinned: conversation.omemoPinned, usesByDefault: usesByDefault, peer: peer)
    }

    private func send(
        _ rows: [Row], items: [String: OutgoingItem], conversationId: Int64, encrypted: Bool, live: Live,
        room: JoinedRoom?, deadline: Date,
        onChange: @escaping @Sendable () -> Void, onPhase: @escaping @Sendable (Phase) -> Void
    ) async -> (sent: Int, failed: Int) {
        let keysLock = encrypted ? ProcessLock(url: omemoLockURL) : nil
        let domain = BareJID(jid).domain
        var sent = 0
        var failed = 0
        // Who can read an encrypted message to a room is settled once, before anything is uploaded.
        var audience = Recipients.members([])
        if encrypted, let room { audience = await recipients(of: room) }

        for row in rows {
            guard row.sendsNow, !Task.isCancelled, var item = items[row.stanzaId] else { break }
            onPhase(.sending(done: sent + failed, total: rows.count))

            var members: [String] = []
            switch audience {
            case .members(let list):
                members = list
            case .failed(let code):
                await fail(row, in: conversationId, code: code)
                failed += 1
                onChange()
                continue
            case .later:
                return (sent, failed)
            }

            if let file = item.attachments.first(where: { !$0.isUploaded }) {
                switch await upload(file, live: live, encrypted: encrypted) {
                case .uploaded(let uploaded):
                    item.attachments = item.attachments.map { $0.id == file.id ? uploaded : $0 }
                case .failed(let code):
                    await fail(row, in: conversationId, code: code)
                    failed += 1
                    onChange()
                    continue
                case .later:
                    return (sent, failed)
                }
            }
            guard !Task.isCancelled else { break }

            switch await write(item, live: live, keysLock: keysLock, members: members) {
            case .written:
                break
            case .failed(let code):
                await fail(row, in: conversationId, code: code)
                failed += 1
                onChange()
                continue
            case .later:
                return (sent, failed)
            }

            switch await confirm(row, live: live, room: room, domain: domain, deadline: deadline) {
            case .confirmed:
                break
            case .rejected:
                // The room sent the message back as an error; the chat says so and the user decides.
                await fail(row, in: conversationId, code: nil)
                failed += 1
                onChange()
                continue
            case .unconfirmed:
                log("The server did not confirm a message; it stays queued")
                return (sent, failed)
            }
            do {
                _ = try await store.updateStatus(conversationId: conversationId, stanzaId: row.stanzaId, to: .sent)
            } catch {
                log("A sent message could not be marked as sent: \(error.localizedDescription)")
            }
            sent += 1
            onChange()
        }
        return (sent, failed)
    }

    private func upload(_ file: Attachment, live: Live, encrypted: Bool) async -> UploadResult {
        do {
            let result = try await live.transfer.upload(file, encrypted: encrypted)
            try await store.setAttachmentUploaded(id: file.id ?? 0, url: result.url, secret: result.secret)
            var uploaded = file
            uploaded.url = result.url
            uploaded.encryptionSecret = result.secret
            return .uploaded(uploaded)
        } catch let failure as UploadFailure {
            log("A shared file was not uploaded: \(failure.code)")
            return failure.isPermanent ? .failed(failure.code) : .later
        } catch {
            log("A shared file was not uploaded: \(error.localizedDescription)")
            return .later
        }
    }

    /// The OMEMO sessions are shared with the app, which may be decrypting at the same moment; the lock keeps the two
    /// from moving the same ratchet.
    private func write(_ item: OutgoingItem, live: Live, keysLock: ProcessLock?, members: [String]) async -> WriteResult {
        if let keysLock {
            guard await keysLock.acquire(timeout: Self.lockTimeout) else {
                log("The encryption keys are in use; the share is left for the app")
                return .later
            }
        }
        defer { keysLock?.release() }
        do {
            let uncovered = try await live.messages.send(item, members: members)
            if !uncovered.isEmpty { log("A group message could not be encrypted for \(uncovered.count) member(s)") }
            return .written
        } catch let failure as OMEMOSendFailure {
            log("An encrypted message was not sent: \(failure.code)")
            return .failed(failure.code)
        } catch {
            log("A shared message was not sent: \(error.localizedDescription)")
            return .later
        }
    }

    /// A person's server answers a ping after it handled the message before it; a room confirms by sending the
    /// message back, or refuses with an error carrying the same id.
    private func confirm(_ row: Row, live: Live, room: JoinedRoom?, domain: String, deadline: Date) async -> Confirmation {
        let remaining = max(1, deadline.timeIntervalSinceNow)
        guard room != nil else {
            let answered = await MinimalSession.ping(client: live.client, domain: domain, timeout: min(Self.pingTimeout, remaining))
            return answered ? .confirmed : .unconfirmed
        }
        switch await live.echoes.wait(for: row.stanzaId, timeout: min(Self.echoTimeout, remaining)) {
        case .reflected?: return .confirmed
        case .rejected?: return .rejected
        case nil: return .unconfirmed
        }
    }

    // MARK: Rooms

    /// Whether the room can be encrypted for, by the rule the app uses (private and not anonymous).
    private func roomSupport(of room: String, live: Live, deadline: Date) async -> OMEMOPeerStatus {
        do {
            let result = try await RoomService.discover(
                live.client.module(.disco), room: Martin.JID(room), timeout: min(8, max(1, deadline.timeIntervalSinceNow)))
            let advertised = Set(result.features)
            var features = RoomFeatures()
            features.isMembersOnly = advertised.contains("muc_membersonly")
            features.isNonAnonymous = advertised.contains("muc_nonanonymous")
            features.isDiscovered = true
            return RoomService.encryptionSupport(of: features)
        } catch {
            log("The share could not read the features of \(room): \(error.localizedDescription)")
            return .unknown
        }
    }

    /// Joins without asking for the room's history, with the nickname and password the app keeps for it. Nothing the
    /// app stores or shows is touched.
    private func join(
        _ room: String, nickname: String, password: String?, support: OMEMOPeerStatus, live: Live, deadline: Date
    ) async -> JoinedRoom? {
        let muc = live.client.module(.muc)
        guard let martinRoom = muc.roomManager.createRoom(
            for: live.client, with: BareJID(room), nickname: nickname, password: password)
        else {
            log("The share could not set up the room \(room)")
            return nil
        }
        live.echoes.expect(room: room)
        // What is left of the time must still be enough for the room to send the messages back.
        let timeout = max(1, min(Self.joinTimeout, deadline.timeIntervalSinceNow - Self.echoTimeout))
        do {
            _ = try await RoomService.joinRoom(muc: muc, room: martinRoom, history: .skip, timeout: timeout)
            return JoinedRoom(room: martinRoom, muc: muc, support: support)
        } catch {
            log("The share could not join \(room): \(error.localizedDescription)")
            Self.leave(muc, martinRoom)
            return nil
        }
    }

    /// Martin also has an `async` variant of `leave` that waits on the stream, which an async caller would pick; this
    /// synchronous wrapper makes sure the one that only sends our departure is used.
    private static func leave(_ muc: MucModule, _ room: RoomProtocol) {
        muc.leave(room: room)
    }

    /// Everybody who should be able to read an encrypted message to the room: whoever is in it, and the members the
    /// room lists for people who are away. A list the room will not give leaves people out, as it does in the app.
    private func recipients(of joined: JoinedRoom) async -> Recipients {
        switch joined.support {
        case .unavailable: return .failed(SendErrorCode.omemoRoomUnsupported)
        case .unknown: return .later
        case .available: break
        }
        async let owners = RoomService.listAffiliates(joined.muc, room: joined.room, affiliation: .owner, timeout: 8)
        async let admins = RoomService.listAffiliates(joined.muc, room: joined.room, affiliation: .admin, timeout: 8)
        async let plainMembers = RoomService.listAffiliates(joined.muc, room: joined.room, affiliation: .member, timeout: 8)
        let lists = await [owners, admins, plainMembers]

        var members = Set(
            ((joined.room as? RoomBase)?.occupants ?? []).compactMap { $0.jid?.bareJid.description }.map(RoomDirectory.normalized))
        for list in lists.compactMap({ $0 }) { members.formUnion(list.map(RoomDirectory.normalized)) }
        if lists.contains(where: { $0 == nil }) {
            log("The members of the group could not all be listed; encrypting for those present and known")
        }
        return .members(members.sorted())
    }

    private func fail(_ row: Row, in conversationId: Int64, code: String?) async {
        do {
            _ = try await store.updateStatus(conversationId: conversationId, stanzaId: row.stanzaId, to: .failed, error: code)
        } catch {
            log("A message could not be marked as not sent: \(error.localizedDescription)")
        }
    }
}
