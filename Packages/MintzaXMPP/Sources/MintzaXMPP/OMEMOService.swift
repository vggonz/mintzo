import Foundation
import Martin
import MartinOMEMO
import MintzaCore

/// Whether a contact can receive OMEMO messages.
public enum OMEMOPeerStatus: Sendable, Equatable {
    /// The contact published at least one device.
    case available
    /// The contact published no devices (or no device list at all).
    case unavailable
    /// The answer could not be obtained (offline, server error).
    case unknown
}

/// Reasons an encrypted message is refused for good. `code` is stored with the message and mapped to text by the UI.
public enum OMEMOSendFailure: Error, Equatable, Sendable {
    /// OMEMO could not be set up on this device.
    case unavailable
    /// The contact has no OMEMO devices.
    case noKeys
    /// Every device of the contact is untrusted or undecided.
    case untrusted
    /// Encryption did not produce a message anyone can read.
    case failed

    public var code: String {
        switch self {
        case .unavailable: return SendErrorCode.omemoUnavailable
        case .noKeys: return SendErrorCode.omemoNoKeys
        case .untrusted: return SendErrorCode.omemoUntrusted
        case .failed: return SendErrorCode.omemoFailed
        }
    }
}

/// OMEMO (XEP-0384, legacy `eu.siacs.conversations.axolotl`): device keys, decryption of what arrives, encryption of what is sent.
///
/// Not tied to an actor: libsignal calls and database access are synchronous and must not hold the main thread.
final class OMEMOService: @unchecked Sendable {
    static let encryptionHintNamespace = "urn:xmpp:eme:0"

    let module: OMEMOModule
    let keys: OMEMOStore
    private let chat: MintzaCore.ChatStore
    private let accountId: Int64
    private let ownJid: String
    /// The ratchet needs messages in order: one decryption at a time, in arrival order.
    private let decryptLock = NSLock()
    private let stateLock = NSLock()
    private var statusCache: [String: (status: OMEMOPeerStatus, date: Date)] = [:]
    private var ownDevicesRefreshedAt = Date.distantPast

    /// MartinOMEMO postpones repairing broken sessions and republishing keys while history is replayed.
    func archiveSyncStarted() { module.mamSyncStarted(for: nil) }

    func archiveSyncFinished() {
        DispatchQueue.global().async { self.module.mamSyncFinished(for: nil) }
    }

    init?(accountId: Int64, ownJid: String, chat: MintzaCore.ChatStore) {
        let keys = OMEMOStore(database: chat.database, accountId: accountId, ownJid: ownJid)
        let storage = MintzaSignalStorage(keys: keys)
        guard let context = SignalContext(withStorage: storage), keys.registrationId() != 0 else { return nil }
        self.keys = keys
        self.chat = chat
        self.accountId = accountId
        self.ownJid = ownJid
        self.module = OMEMOModule(aesGCMEngine: MintzaAESGCMEngine(), signalContext: context, signalStorage: storage)
    }

    /// Our own keys are published, so contacts can answer. False while the stream is still starting.
    var isReady: Bool { module.isReady }

    func waitUntilReady(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !module.isReady, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return module.isReady
    }

    // MARK: Decrypting

    /// Whether the stanza carries OMEMO content (or a key exchange) for us.
    static func isOMEMO(_ message: Martin.Message) -> Bool {
        message.element.findChild(name: "encrypted", xmlns: OMEMOModule.XMLNS) != nil
    }

    /// Turns an OMEMO stanza into library-free data, decrypting it. Returns `nil` for stanzas with nothing to show
    /// (key exchanges, copies of messages we already used the key of).
    func inbound(from message: Martin.Message, origin: MessageOrigin) -> InboundMessage? {
        let encrypted = message.element.findChild(name: "encrypted", xmlns: OMEMOModule.XMLNS)
        let hasPayload = encrypted?.findChild(name: "payload") != nil
        // What the message looks like if it cannot be read, taken before decryption alters the stanza.
        let unreadable = MintzaMessageModule.inbound(from: message)
        guard let sender = message.from?.bareJid else { return hasPayload ? unreadable : nil }

        var serverId: String?
        if case .archive(let id, _, _) = origin {
            serverId = id
        } else {
            serverId = unreadable.stanzaIds[ownJid]
        }
        let stanzaId = message.id ?? message.originId

        decryptLock.lock()
        defer { decryptLock.unlock() }

        // A message that is stored already must not use up its one-time key again; handing it on lets the store merge it.
        if hasPayload, chat.hasMessage(
            accountId: accountId, serverId: serverId, stanzaId: stanzaId, senderJid: sender.description)
        {
            return unreadable
        }

        switch module.decode(message: message, from: sender, serverMsgId: serverId) {
        case .successMessage(let decrypted, _):
            var readable = MintzaMessageModule.inbound(from: decrypted)
            readable.encryption = nil
            readable.isDecrypted = true
            return readable
        case .successTransportKey:
            return nil
        case .failure:
            return hasPayload ? unreadable : nil
        }
    }

    // MARK: Contacts' devices

    private enum DeviceList {
        case devices([Int32])
        /// Definitely no OMEMO: no list was ever published or the contact's server refuses to say.
        case none
        case failed
    }

    private nonisolated static func isDefinitive(_ error: XMPPError) -> Bool {
        switch error.errorCondition {
        case .item_not_found, .service_unavailable, .feature_not_implemented, .forbidden, .not_authorized,
            .subscription_required, .registration_required:
            return true
        default:
            return false
        }
    }

    private func fetchDeviceList(of jid: String, timeout: TimeInterval = 20) async -> DeviceList {
        guard let pubsub = module.pubsubModule else { return .failed }
        return await Self.retrieveDeviceList(pubsub: pubsub, jid: BareJID(jid), timeout: timeout)
    }

    private nonisolated static func retrieveDeviceList(pubsub: PubSubModule, jid: BareJID, timeout: TimeInterval) async -> DeviceList {
        await withCheckedContinuation { continuation in
            // Whichever comes first, the answer or the deadline, resumes the continuation; the other is ignored.
            let gate = OnceGate()
            func finish(_ list: DeviceList) {
                if gate.claim() { continuation.resume(returning: list) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(.failed) }
            pubsub.retrieveItems(from: jid, for: OMEMOModule.DEVICES_LIST_NODE, limit: .lastItems(1)) { result in
                switch result {
                case .success(let items):
                    guard let list = items.items.first?.payload, list.name == "list", list.xmlns == OMEMOModule.XMLNS else {
                        return finish(.none)
                    }
                    let ids = list.mapChildren(transform: { $0.getAttribute("id") })
                        .compactMap { UInt32($0) }
                        .map { Int32(bitPattern: $0) }
                    finish(ids.isEmpty ? .none : .devices(ids))
                case .failure(let error):
                    finish(isDefinitive(error.error) ? .none : .failed)
                }
            }
        }
    }

    /// Asks the contact's server whether they publish OMEMO devices. Answers are cached for a while; failures are not.
    func status(of jid: String, refresh: Bool = false) async -> OMEMOPeerStatus {
        if !refresh, let cached = cachedStatus(jid) { return cached }
        let status: OMEMOPeerStatus
        switch await fetchDeviceList(of: jid, timeout: 8) {
        case .devices: status = .available
        case .none: status = .unavailable
        case .failed: return .unknown
        }
        stateLock.withLock { statusCache[jid] = (status, Date()) }
        return status
    }

    private func cachedStatus(_ jid: String) -> OMEMOPeerStatus? {
        stateLock.withLock {
            guard let entry = statusCache[jid] else { return nil }
            let lifetime: TimeInterval = entry.status == .available ? 600 : 60
            return Date().timeIntervalSince(entry.date) < lifetime ? entry.status : nil
        }
    }

    /// Brings the stored knowledge about a contact's devices up to date and returns it, for the fingerprints screen.
    func refreshIdentities(of jid: String) async -> [OMEMOIdentity] {
        if case .devices(let ids) = await fetchDeviceList(of: jid) {
            await prepareSessions(for: jid, devices: ids)
        }
        return keys.identities(name: jid)
    }

    /// Marks stored devices as active or not according to the published list, and builds sessions for new ones.
    private func prepareSessions(for jid: String, devices published: [Int32]) async {
        // Our own device is in our own list but needs no session with itself.
        let ownDevice = jid == keys.ownJid ? Int32(bitPattern: keys.registrationId()) : nil
        let ids = published.filter { $0 != ownDevice }
        for identity in keys.identities(name: jid) where !identity.isOwn {
            _ = keys.setActive(ids.contains(identity.deviceId), name: jid, deviceId: identity.deviceId)
        }
        let missing = ids.filter { !keys.containsSession(name: jid, deviceId: $0) }
        await buildSessions(missing.map { SignalAddress(name: jid, deviceId: $0) }, timeout: 15)
        for id in ids {
            _ = keys.setActive(true, name: jid, deviceId: id)
        }
    }

    private func buildSessions(_ addresses: [SignalAddress], timeout: TimeInterval) async {
        guard !addresses.isEmpty else { return }
        let module = self.module
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let gate = OnceGate()
            let group = DispatchGroup()
            for address in addresses {
                group.enter()
                module.buildSession(forAddress: address) { group.leave() }
            }
            group.notify(queue: .global()) { if gate.claim() { continuation.resume() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if gate.claim() { continuation.resume() } }
        }
    }

    /// Messages we send are also encrypted for our other devices, so they can show what we wrote elsewhere.
    private func prepareOwnDevices() async {
        let due = stateLock.withLock { () -> Bool in
            guard Date().timeIntervalSince(ownDevicesRefreshedAt) > 300 else { return false }
            ownDevicesRefreshedAt = Date()
            return true
        }
        guard due else { return }
        if case .devices(let ids) = await fetchDeviceList(of: ownJid, timeout: 8) {
            await prepareSessions(for: ownJid, devices: ids)
        }
    }

    // MARK: Encrypting

    /// Turns `message` into an OMEMO message for the contact's trusted devices (and our other devices).
    /// Throws `OMEMOSendFailure` when sending can never work, and other errors when trying again later may.
    func encrypt(_ message: Martin.Message, to peer: String) async throws -> Martin.Message {
        let ids: [Int32]
        switch await fetchDeviceList(of: peer) {
        case .devices(let list): ids = list
        case .none: throw OMEMOSendFailure.noKeys
        case .failed: throw XMPPError.remote_server_timeout
        }
        await prepareSessions(for: peer, devices: ids)
        await prepareOwnDevices()

        let identities = keys.identities(name: peer)
        let usable = ids.filter { id in
            keys.containsSession(name: peer, deviceId: id)
                && identities.first(where: { $0.deviceId == id })?.status.canReceiveMessages == true
        }
        guard !usable.isEmpty else {
            let hasKnownDevices = ids.contains { id in identities.contains { $0.deviceId == id } }
            throw hasKnownDevices ? OMEMOSendFailure.untrusted : OMEMOSendFailure.noKeys
        }

        var outcome: EncryptionResult<Martin.Message, SignalError>?
        module.encode(message: message, forAddresses: usable.map { SignalAddress(name: peer, deviceId: $0) }) { outcome = $0 }
        guard case .successMessage(let encoded, _) = outcome, Self.addressesAnyDevice(of: encoded, in: usable) else {
            throw OMEMOSendFailure.failed
        }
        let hint = Element(name: "encryption", xmlns: Self.encryptionHintNamespace)
        hint.setAttribute("namespace", value: OMEMOModule.XMLNS)
        hint.setAttribute("name", value: "OMEMO")
        encoded.addChild(hint)
        return encoded
    }

    /// libsignal skips devices whose session cannot encrypt without saying so; a message nobody can read must not be sent.
    private static func addressesAnyDevice(of message: Martin.Message, in devices: [Int32]) -> Bool {
        guard let header = message.element.findChild(name: "encrypted", xmlns: OMEMOModule.XMLNS)?.findChild(name: "header") else {
            return false
        }
        let wanted = Set(devices.map { String($0) })
        return header.getChildren(name: "key").contains { key in key.getAttribute("rid").map(wanted.contains) ?? false }
    }
}
