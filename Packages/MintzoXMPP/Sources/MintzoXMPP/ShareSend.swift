import Foundation
import Martin
import MintzoCore

/// What the share extension does once the user has picked a contact: signs in with a minimal session (no presence),
/// uploads and sends what was shared, and hands over to the app whatever it could not finish.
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
    }

    private struct Row {
        let stanzaId: String
        let sendsNow: Bool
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

    /// Sends `content` to the contact `peer`. `onChange` is called whenever the database changed, so the app can
    /// refresh; `onPhase` reports progress. Throws only when the database cannot be used, and then nothing was queued.
    public func run(
        _ content: SharedContent, to peer: String, usesOMEMOByDefault: Bool, timeout: TimeInterval = 45,
        onChange: @escaping @Sendable () -> Void = {}, onPhase: @escaping @Sendable (Phase) -> Void = { _ in }
    ) async throws -> Outcome {
        let deadline = Date().addingTimeInterval(timeout)
        let conversation = try await store.conversation(accountId: accountId, jid: peer, kind: .chat)
        guard conversation.id != nil else { throw Failure.conversationUnavailable }

        // While the app flushes its own queue nothing is sent from here; the rows still go in, and the app reaches them.
        let outbox = ProcessLock(url: outboxLockURL)
        let ownsOutbox = await outbox.acquire(timeout: min(Self.lockTimeout, timeout / 4))
        defer { if ownsOutbox { outbox.release() } }

        var live: Live?
        if ownsOutbox {
            onPhase(.connecting)
            live = await connect(deadline: min(deadline, Date().addingTimeInterval(Self.connectBudget)))
        } else {
            log("The app is sending its queue; the share is left for it")
        }

        let result: Result<Outcome, Error>
        do {
            result = .success(try await deliver(
                content, conversation: conversation, live: live, usesOMEMOByDefault: usesOMEMOByDefault,
                deadline: deadline, onChange: onChange, onPhase: onPhase))
        } catch {
            result = .failure(error)
        }
        if let client = live?.client { try? await client.disconnect(force: true) }
        return try result.get()
    }

    // MARK: Session

    private func connect(deadline: Date) async -> Live? {
        let (client, selector) = MinimalSession.makeClient(jid: jid, password: password, log: log)
        let directory = RoomDirectory(store: store, accountId: accountId)
        // Decryption never happens here (the message module ignores everything that arrives), so no key lock is needed.
        let omemo = OMEMOService(
            accountId: accountId, ownJid: OMEMOAddress.bare(jid), chat: store, directory: directory)
        let messages = MintzoMessageModule(omemo: omemo, ignoresLiveRooms: true, ignoresInbound: true) { _, _ in }

        MinimalSession.registerCore(on: client, appInfo: appInfo)
        let modules = client.modulesManager
        modules.register(PubSubModule())
        if let omemo { modules.register(omemo.module) }
        modules.register(PingModule())
        modules.register(HttpFileUploadModule())
        modules.register(messages)

        do {
            try await MinimalSession.connect(client, selector: selector, deadline: deadline)
        } catch {
            log("The share could not connect: \(error)")
            return nil
        }
        return Live(client: client, omemo: omemo, messages: messages, transfer: FileTransfer(client: client, files: attachments))
    }

    // MARK: Delivery

    private func deliver(
        _ content: SharedContent, conversation: MintzoCore.Conversation, live: Live?, usesOMEMOByDefault: Bool, deadline: Date,
        onChange: @escaping @Sendable () -> Void, onPhase: @escaping @Sendable (Phase) -> Void
    ) async throws -> Outcome {
        guard let conversationId = conversation.id else { throw Failure.conversationUnavailable }
        let encrypted = await shouldEncrypt(conversation, live: live, usesByDefault: usesOMEMOByDefault)
        let plan = SharePlanner.plan(content, encrypted: encrypted)
        var outcome = Outcome(omittedFiles: plan.omittedFiles, skippedLongText: plan.skippedLongText)
        guard !plan.isEmpty else { return outcome }

        var rows: [Row] = []
        for message in plan.messages {
            let stanzaId = UUID().uuidString
            switch message.payload {
            case .file(let draft):
                _ = try await store.queueOutgoing(
                    accountId: accountId, conversationJid: conversation.jid, kind: .chat, myJid: jid,
                    stanzaId: stanzaId, body: "", isEncrypted: encrypted, attachments: [draft])
            case .text(let text):
                _ = try await store.queueOutgoing(
                    accountId: accountId, conversationJid: conversation.jid, kind: .chat, myJid: jid,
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

        let ids = Set(rows.map(\.stanzaId))
        let pending = try await store.pendingOutgoingItems(accountId: accountId)
        var items: [String: OutgoingItem] = [:]
        for item in pending where ids.contains(item.message.stanzaId) { items[item.message.stanzaId] = item }

        // A run that takes too long is cancelled; whatever was not confirmed stays in the outbox.
        let sender = Task {
            await self.send(
                rows, items: items, conversationId: conversationId, encrypted: encrypted, live: live, deadline: deadline,
                onChange: onChange, onPhase: onPhase)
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
    private func shouldEncrypt(_ conversation: MintzoCore.Conversation, live: Live?, usesByDefault: Bool) async -> Bool {
        let supportsOMEMO = live.map { $0.omemo != nil } ?? true
        var peer: OMEMOPeerStatus?
        if EncryptionPolicy.needsPeerStatus(
            supportsOMEMO: supportsOMEMO, omemoEnabled: conversation.omemoEnabled,
            omemoPinned: conversation.omemoPinned, usesByDefault: usesByDefault)
        {
            if let omemo = live?.omemo {
                let status = await omemo.status(of: conversation.jid)
                if status == .available, let id = conversation.id {
                    _ = await omemo.waitUntilReady(timeout: 5)
                    _ = try? await store.enableOMEMOIfUndecided(conversationId: id)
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
        _ rows: [Row], items: [String: OutgoingItem], conversationId: Int64, encrypted: Bool, live: Live, deadline: Date,
        onChange: @escaping @Sendable () -> Void, onPhase: @escaping @Sendable (Phase) -> Void
    ) async -> (sent: Int, failed: Int) {
        let keysLock = encrypted ? ProcessLock(url: omemoLockURL) : nil
        let domain = BareJID(jid).domain
        var sent = 0
        var failed = 0

        for row in rows {
            guard row.sendsNow, !Task.isCancelled, var item = items[row.stanzaId] else { break }
            onPhase(.sending(done: sent + failed, total: rows.count))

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

            switch await write(item, live: live, keysLock: keysLock) {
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

            let remaining = max(1, deadline.timeIntervalSinceNow)
            guard await MinimalSession.ping(client: live.client, domain: domain, timeout: min(Self.pingTimeout, remaining))
            else {
                log("The server did not confirm a message; it stays queued")
                break
            }
            _ = try? await store.updateStatus(conversationId: conversationId, stanzaId: row.stanzaId, to: .sent)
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
    private func write(_ item: OutgoingItem, live: Live, keysLock: ProcessLock?) async -> WriteResult {
        if let keysLock {
            guard await keysLock.acquire(timeout: Self.lockTimeout) else {
                log("The encryption keys are in use; the share is left for the app")
                return .later
            }
        }
        defer { keysLock?.release() }
        do {
            _ = try await live.messages.send(item, members: [])
            return .written
        } catch let failure as OMEMOSendFailure {
            log("An encrypted message was not sent: \(failure.code)")
            return .failed(failure.code)
        } catch {
            log("A shared message was not sent: \(error.localizedDescription)")
            return .later
        }
    }

    private func fail(_ row: Row, in conversationId: Int64, code: String) async {
        _ = try? await store.updateStatus(conversationId: conversationId, stanzaId: row.stanzaId, to: .failed, error: code)
    }
}
