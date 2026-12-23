import Foundation
import Martin
import MartinOMEMO
import MintzoCore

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
    /// The group cannot be end-to-end encrypted: it is open to anyone or hides who its members are.
    case roomUnsupported
    /// No other member of the group has a device that can be written to.
    case roomNoKeys

    public var code: String {
        switch self {
        case .unavailable: return SendErrorCode.omemoUnavailable
        case .noKeys: return SendErrorCode.omemoNoKeys
        case .untrusted: return SendErrorCode.omemoUntrusted
        case .failed: return SendErrorCode.omemoFailed
        case .roomUnsupported: return SendErrorCode.omemoRoomUnsupported
        case .roomNoKeys: return SendErrorCode.omemoRoomNoKeys
        }
    }
}

/// Why a device could not be removed.
public enum OMEMODeviceFailure: Error, Equatable, Sendable {
    /// The device this app runs on can't be removed: it is the one in use.
    case thisDevice
    /// There is no connection to the server.
    case offline
    /// The server still lists the device: the change was refused or is slow to arrive.
    case notConfirmed
}

/// OMEMO (XEP-0384, legacy `eu.siacs.conversations.axolotl`): device keys, decryption of what arrives, encryption of what is sent.
///
/// Not tied to an actor: libsignal calls and database access are synchronous and must not hold the main thread.
final class OMEMOService: @unchecked Sendable {
    static let encryptionHintNamespace = "urn:xmpp:eme:0"

    let module: OMEMOModule
    let keys: OMEMOStore
    let directory: RoomDirectory
    private let chat: MintzoCore.ChatStore
    private let accountId: Int64
    private let ownJid: String
    /// The ratchet needs messages in order: one decryption at a time, in arrival order.
    private let decryptLock = NSLock()
    /// The same rule between the app and its notification extension, which share the keys and sessions.
    private let processLock: ProcessLock?
    /// The extension takes `processLock` for its whole run (it must also store what it decrypted before the app can look
    /// at the same message), so decrypting does not take it again.
    private let holdsProcessLock: Bool
    private static let processLockTimeout: TimeInterval = 8
    private let stateLock = NSLock()
    private var statusCache: [String: (status: OMEMOPeerStatus, date: Date)] = [:]
    private var memberDevices: [String: (devices: DeviceList, date: Date)] = [:]
    private var ownDevicesRefreshedAt = Date.distantPast
    private var ownPublicationCheckedAt = Date.distantPast
    private var logSink: (@Sendable (String) -> Void)?

    /// Where the diagnostics of this service go. Lines carry device numbers and counts, never an address or anything
    /// that was written.
    func setLog(_ sink: @escaping @Sendable (String) -> Void) {
        stateLock.withLock { logSink = sink }
    }

    private func note(_ text: String) {
        stateLock.withLock { logSink }?(text)
    }

    /// MartinOMEMO postpones repairing broken sessions and republishing keys while history is replayed.
    func archiveSyncStarted() { module.mamSyncStarted(for: nil) }

    func archiveSyncFinished() {
        DispatchQueue.global().async { self.module.mamSyncFinished(for: nil) }
    }

    /// The same, returning once the used keys are removed locally; the bundle and session messages go out on their own.
    func archiveSyncFinishedAndWait() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                self.module.mamSyncFinished(for: nil)
                continuation.resume()
            }
        }
    }

    init?(
        accountId: Int64, ownJid: String, chat: MintzoCore.ChatStore, directory: RoomDirectory,
        processLock: ProcessLock? = nil, holdsProcessLock: Bool = false
    ) {
        let keys = OMEMOStore(database: chat.database, accountId: accountId, ownJid: ownJid)
        let storage = MintzoSignalStorage(keys: keys)
        guard let context = SignalContext(withStorage: storage), keys.registrationId() != 0 else { return nil }
        self.keys = keys
        self.chat = chat
        self.accountId = accountId
        self.ownJid = ownJid
        self.directory = directory
        self.processLock = processLock
        self.holdsProcessLock = holdsProcessLock
        self.module = OMEMOModule(aesGCMEngine: MintzoAESGCMEngine(), signalContext: context, signalStorage: storage)
    }

    /// Takes the in-process lock and, unless the extension already holds it, the one shared with the other process.
    /// Returns what lets both go. When the other process keeps the lock for too long, decryption goes ahead without it:
    /// a message that cannot be read is worse than the small chance of both processes decrypting at once.
    private func lockDecryption() -> () -> Void {
        decryptLock.lock()
        let tookProcessLock = !holdsProcessLock && (processLock?.acquireBlocking(timeout: Self.processLockTimeout) ?? false)
        return { [self] in
            if tookProcessLock { processLock?.release() }
            decryptLock.unlock()
        }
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
        let unreadable = MintzoMessageModule.inbound(from: message)
        guard let sender = message.from?.bareJid else { return hasPayload ? unreadable : nil }

        var serverId: String?
        if case .archive(let id, _, _) = origin {
            serverId = id
        } else {
            serverId = unreadable.stanzaIds[ownJid]
        }
        let stanzaId = message.id ?? message.originId

        let unlock = lockDecryption()
        defer { unlock() }

        // A message that is stored already must not use up its one-time key again; handing it on lets the store merge it.
        if hasPayload, chat.hasMessage(
            accountId: accountId, serverId: serverId, stanzaId: stanzaId, senderJid: sender.description)
        {
            return unreadable
        }
        return decode(
            message, from: sender, serverId: serverId, unreadable: unreadable, hasPayload: hasPayload,
            resource: message.from?.resource, at: Self.arrivalDate(of: message, origin: origin),
            source: Self.describe(origin))
    }

    /// Where a message came from, for the log.
    private static func describe(_ origin: MessageOrigin) -> String {
        switch origin {
        case .live: return "live"
        case .carbonReceived: return "carbon of a received message"
        case .carbonSent: return "carbon of a sent message"
        case .archive(_, _, let isCatchUp): return isCatchUp ? "archive, catching up" : "archive, history"
        }
    }

    /// When the message was written, as far as we can tell, for the "last seen" of the device that wrote it.
    private static func arrivalDate(of message: Martin.Message, origin: MessageOrigin) -> Date {
        let now = Date()
        let stamp: Date?
        if case .archive(_, let timestamp, _) = origin {
            stamp = timestamp ?? message.delay?.stamp
        } else {
            stamp = message.delay?.stamp
        }
        return min(stamp ?? now, now)
    }

    /// Runs the decryption with the lock held, mapping the outcome to what the app stores. `resource` and `date`
    /// tell which client wrote the message and when, to recognize the device in the fingerprints screen.
    private func decode(
        _ message: Martin.Message, from sender: BareJID, serverId: String?, unreadable: InboundMessage, hasPayload: Bool,
        resource: String?, at date: Date, source: String
    ) -> InboundMessage? {
        // Read before decrypting, which takes the encrypted element out of the stanza.
        let device = Self.senderDevice(of: message)
        let recipients = Self.recipientDevices(of: message)
        switch module.decode(message: message, from: sender, serverMsgId: serverId) {
        case .successMessage(let decrypted, _):
            if let device {
                keys.recordActivity(name: sender.description, deviceId: device, resource: resource, at: date)
            }
            var readable = MintzoMessageModule.inbound(from: decrypted)
            readable.encryption = nil
            readable.isDecrypted = true
            return readable
        case .successTransportKey:
            return nil
        case .failure(let error):
            if hasPayload {
                reportUnreadable(error, from: sender, device: device, writtenFor: recipients, source: source)
            }
            return hasPayload ? unreadable : nil
        }
    }

    /// One line about a message that could not be read: enough to tell a message that was not written for this device
    /// from a session that broke. When another device of ours left this one out, our published keys are checked.
    private func reportUnreadable(
        _ error: SignalError, from sender: BareJID, device: Int32?, writtenFor recipients: Set<String>, source: String
    ) {
        // A message read before: the store merges it, there is nothing to look into.
        if case .duplicateMessage = error { return }
        let ours = keys.registrationId()
        let isOwnAccount = sender.description.lowercased() == ownJid.lowercased()
        // What we sent comes back from the server without a key for this device; there is nothing to read in it.
        if isOwnAccount, device == Int32(bitPattern: ours) { return }
        let addressed = recipients.contains(String(ours))
        let writer = device.map { String(UInt32(bitPattern: $0)) } ?? "unknown"
        note(
            "omemo: a message could not be read (\(source)); written by \(isOwnAccount ? "another device of ours" : "a contact's device") "
                + "\(writer) for devices [\(recipients.sorted().joined(separator: ","))]; this device \(ours) was "
                + "\(addressed ? "addressed" : "NOT addressed"); error: \(error)")
        // The notification extension only reads; fixing what we publish is up to the app.
        if isOwnAccount, !addressed, !holdsProcessLock {
            Task.detached(priority: .utility) { [self] in await checkOwnPublication() }
        }
    }

    /// Looks at what we publish for other devices of ours when one of them has just written a message without a key
    /// for this device: it did not know of us, or could not fetch our keys. The device list is put back if this device
    /// is missing from it. Looks at most once in ten minutes.
    private func checkOwnPublication() async {
        let due = stateLock.withLock { () -> Bool in
            guard Date().timeIntervalSince(ownPublicationCheckedAt) > 600 else { return false }
            ownPublicationCheckedAt = Date()
            return true
        }
        guard due else { return }
        let device = Int32(bitPattern: keys.registrationId())
        switch await fetchDeviceList(of: ownJid, timeout: 10) {
        case .devices(let ids):
            let isListed = ids.contains(device)
            note("omemo: our device list has \(ids.count) device(s); this device is \(isListed ? "on" : "NOT on") it")
            // Publishing the list again, with no device taken off, adds this one if it is missing.
            if !isListed { module.removeDevices(withIds: []) }
        case .none:
            note("omemo: our device list is empty or missing; publishing it again")
            module.removeDevices(withIds: [])
        case .failed:
            note("omemo: our device list could not be read")
        }
        if let pubsub = module.pubsubModule {
            let node = "\(OMEMOModule.XMLNS).bundles:\(keys.registrationId())"
            switch await Self.bundleExists(pubsub: pubsub, jid: BareJID(ownJid), node: node, timeout: 10) {
            case true?: note("omemo: the keys of this device are published")
            case false?: note("omemo: the keys of this device are NOT published")
            case nil: note("omemo: the keys of this device could not be looked up")
            }
        }
    }

    /// Whether `node` holds a bundle; `nil` when the server did not say.
    private nonisolated static func bundleExists(pubsub: PubSubModule, jid: BareJID, node: String, timeout: TimeInterval) async -> Bool? {
        await withCheckedContinuation { continuation in
            let gate = OnceGate()
            func finish(_ exists: Bool?) {
                if gate.claim() { continuation.resume(returning: exists) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(nil) }
            pubsub.retrieveItems(from: jid, for: node, limit: .lastItems(1)) { result in
                switch result {
                case .success(let items): finish(items.items.first?.payload != nil)
                case .failure(let error): finish(isDefinitive(error.error) ? false : nil)
                }
            }
        }
    }

    /// The device an encrypted message comes from.
    private static func senderDevice(of message: Martin.Message) -> Int32? {
        guard let header = message.element.findChild(name: "encrypted", xmlns: OMEMOModule.XMLNS)?.findChild(name: "header"),
            let sid = UInt32(header.getAttribute("sid") ?? "")
        else { return nil }
        return Int32(bitPattern: sid)
    }

    /// The same for a message sent to a room. A room names the sender only by nickname, so the address of the person
    /// behind it comes from the room directory; when it is unknown the message stays unreadable.
    func inboundGroup(from message: Martin.Message, origin: MessageOrigin) -> InboundMessage? {
        let encrypted = message.element.findChild(name: "encrypted", xmlns: OMEMOModule.XMLNS)
        // Without a payload there is nothing to show, and a key exchange belongs in a one-to-one chat.
        guard let encrypted, encrypted.findChild(name: "payload") != nil else { return nil }
        let unreadable = MintzoMessageModule.inbound(from: message)
        guard let room = message.from?.bareJid.description, let nickname = message.from?.resource,
            let header = encrypted.findChild(name: "header"), let sid = UInt32(header.getAttribute("sid") ?? "")
        else { return unreadable }
        let roomJid = RoomDirectory.normalized(room)

        let serverId: String?
        if case .archive(let id, _, _) = origin {
            serverId = id
        } else {
            serverId = unreadable.stanzaIds[roomJid] ?? unreadable.stanzaIds[room]
        }
        let ownDevice = keys.registrationId()

        let unlock = lockDecryption()
        defer { unlock() }

        guard let senderJid = senderAddress(
            of: nickname, in: roomJid, device: sid, key: Self.keyElement(in: header, for: ownDevice))
        else { return unreadable }
        let isOwn = senderJid == RoomDirectory.normalized(ownJid)
        // What we sent ourselves comes back from the room without a key for this device.
        if isOwn, sid == ownDevice { return unreadable }

        // The store knows the message as written by us (from any device of ours) or by the occupant, depending on who it is.
        let occupantJid = message.from?.description ?? room
        let storedSenders = isOwn ? [RoomDirectory.normalized(ownJid), occupantJid] : [occupantJid]
        let stanzaId = message.id ?? message.originId
        if storedSenders.contains(where: {
            chat.hasMessage(accountId: accountId, serverId: serverId, stanzaId: stanzaId, senderJid: $0)
        }) {
            return unreadable
        }
        return decode(
            message, from: BareJID(senderJid), serverId: serverId, unreadable: unreadable, hasPayload: true,
            resource: nil, at: Self.arrivalDate(of: message, origin: origin), source: "group, " + Self.describe(origin))
    }

    private static func keyElement(in header: Element, for device: UInt32) -> Element? {
        header.getChildren(name: "key").first { $0.getAttribute("rid") == String(device) }
    }

    /// The address behind a nickname: what the directory saw, or else the one member of the room that is known to
    /// have this device. The second way is only for messages that continue a session we already have: a message that
    /// starts one could otherwise be passed off as coming from any member.
    private func senderAddress(of nickname: String, in room: String, device sid: UInt32, key: Element?) -> String? {
        if let known = directory.realJid(room: room, nickname: nickname) { return known }
        // The directory is fed from a Martin queue, so a message can overtake the presence of a person who has just
        // arrived (whose first message carries a pre-key); the room itself answers synchronously. The notification
        // extension has no room module, and anybody may address a stanza to it, so a missing module is not an error.
        if let context = module.context,
            let occupant = context.moduleOrNil(.muc)?.roomManager.room(for: context, with: BareJID(room))?.occupant(nickname: nickname),
            let address = occupant.jid?.bareJid.description
        {
            directory.record(room: room, occupants: [nickname: address])
            return RoomDirectory.normalized(address)
        }
        guard let key, key.getAttribute("prekey") != "true", key.getAttribute("prekey") != "1" else { return nil }
        let owners = directory.knownMembers(of: room).filter {
            keys.containsSession(name: $0, deviceId: Int32(bitPattern: sid))
        }
        return owners.count == 1 ? owners.first : nil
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
    /// For our own address, "available" means another device of ours is published: a note to ourselves can only be
    /// read by the other devices.
    func status(of jid: String, refresh: Bool = false) async -> OMEMOPeerStatus {
        if !refresh, let cached = cachedStatus(jid) { return cached }
        let status: OMEMOPeerStatus
        switch await fetchDeviceList(of: jid, timeout: 8) {
        case .devices(let ids):
            let thisDevice = Int32(bitPattern: keys.registrationId())
            status = jid != ownJid || ids.contains(where: { $0 != thisDevice }) ? .available : .unavailable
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

    /// Takes one of our other devices off our published device list and deletes its keys, so nobody encrypts for it
    /// any more. A device that is still in use puts itself back on the list the next time it connects.
    func removeOwnDevice(_ deviceId: Int32) async throws {
        guard deviceId != Int32(bitPattern: keys.registrationId()) else { throw OMEMODeviceFailure.thisDevice }
        module.removeDevices(withIds: [deviceId])
        // The module publishes the shortened list in the background: ask until the server shows it.
        var confirmed = false
        for _ in 0..<5 where !confirmed {
            try await Task.sleep(nanoseconds: 1_500_000_000)
            if case .devices(let ids) = await fetchDeviceList(of: ownJid, timeout: 8), !ids.contains(deviceId) {
                confirmed = true
            }
        }
        guard confirmed else { throw OMEMODeviceFailure.notConfirmed }
        keys.deleteIdentity(name: ownJid, deviceId: deviceId)
        stateLock.withLock {
            ownDevicesRefreshedAt = .distantPast
            statusCache[ownJid] = nil
        }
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
            if peer == ownJid { reportNoteToSelf(published: ids, usable: usable, identities: identities, written: []) }
            // The note to ourselves has no other reader when this is our only device.
            let thisDevice = peer == ownJid ? Int32(bitPattern: keys.registrationId()) : nil
            let hasKnownDevices = ids.contains { id in id != thisDevice && identities.contains { $0.deviceId == id } }
            throw hasKnownDevices ? OMEMOSendFailure.untrusted : OMEMOSendFailure.noKeys
        }

        var outcome: EncryptionResult<Martin.Message, SignalError>?
        module.encode(message: message, forAddresses: usable.map { SignalAddress(name: peer, deviceId: $0) }) { outcome = $0 }
        guard case .successMessage(let encoded, _) = outcome, Self.addressesAnyDevice(of: encoded, in: usable) else {
            throw OMEMOSendFailure.failed
        }
        if peer == ownJid { reportNoteToSelf(published: ids, usable: usable, identities: identities, written: Self.recipientDevices(of: encoded)) }
        let hint = Element(name: "encryption", xmlns: Self.encryptionHintNamespace)
        hint.setAttribute("namespace", value: OMEMOModule.XMLNS)
        hint.setAttribute("name", value: "OMEMO")
        encoded.addChild(hint)
        return encoded
    }

    /// Which of our other devices a note to ourselves was written for, and why the others were left out.
    private func reportNoteToSelf(published: [Int32], usable: [Int32], identities: [OMEMOIdentity], written: Set<String>) {
        let thisDevice = Int32(bitPattern: keys.registrationId())
        let others = published.filter { $0 != thisDevice }
        let skipped = others.filter { !usable.contains($0) }.map { id -> String in
            let name = String(UInt32(bitPattern: id))
            guard keys.containsSession(name: ownJid, deviceId: id) else { return "\(name): no session" }
            let status = identities.first(where: { $0.deviceId == id })?.status
            guard let status else { return "\(name): not known" }
            return "\(name): \(status.trust)\(status.isActive ? "" : ", not on its list")"
        }
        note(
            "omemo: note to ourselves written for devices [\(written.sorted().joined(separator: ","))]; "
                + "\(others.count) other device(s) published, \(usable.count) usable"
                + (skipped.isEmpty ? "" : "; left out: " + skipped.joined(separator: ", ")))
    }

    /// libsignal skips devices whose session cannot encrypt without saying so; a message nobody can read must not be sent.
    private static func addressesAnyDevice(of message: Martin.Message, in devices: [Int32]) -> Bool {
        let wanted = Set(devices.map { String($0) })
        return recipientDevices(of: message).contains { wanted.contains($0) }
    }

    /// The devices an encrypted message carries a key for.
    private static func recipientDevices(of message: Martin.Message) -> Set<String> {
        guard let header = message.element.findChild(name: "encrypted", xmlns: OMEMOModule.XMLNS)?.findChild(name: "header") else {
            return []
        }
        return Set(header.getChildren(name: "key").compactMap { $0.getAttribute("rid") })
    }

    // MARK: Encrypting for a group

    /// An encrypted message for a room, and the members it could not be written for.
    struct GroupEncryption {
        var message: Martin.Message
        /// Members without a usable device: they cannot read this message.
        var uncovered: [String]
    }

    /// Turns `message` into an OMEMO message for every usable device of the other `members` of a group (and our other
    /// devices). Throws `OMEMOSendFailure` when sending can never work, and other errors when trying again later may.
    func encryptGroup(_ message: Martin.Message, to members: [String]) async throws -> GroupEncryption {
        let own = RoomDirectory.normalized(ownJid)
        let others = Set(members.map(RoomDirectory.normalized)).subtracting([own]).sorted()
        guard !others.isEmpty else { throw OMEMOSendFailure.roomNoKeys }

        // Everybody's devices at once: a slow server must not make the whole group wait once per member.
        let lists = await withTaskGroup(of: (String, DeviceList).self) { group -> [String: DeviceList] in
            for jid in others { group.addTask { (jid, await self.memberDeviceList(of: jid)) } }
            var result: [String: DeviceList] = [:]
            for await (jid, list) in group { result[jid] = list }
            return result
        }
        var devices: [String: [Int32]] = [:]
        var unanswered = false
        for (jid, list) in lists {
            switch list {
            case .devices(let ids): devices[jid] = ids
            case .none: break
            case .failed: unanswered = true
            }
        }
        if devices.isEmpty { throw unanswered ? XMPPError.remote_server_timeout : OMEMOSendFailure.roomNoKeys }

        await withTaskGroup(of: Void.self) { group in
            for (jid, ids) in devices { group.addTask { await self.prepareSessions(for: jid, devices: ids) } }
        }
        await prepareOwnDevices()

        var addresses: [SignalAddress] = []
        for (jid, ids) in devices {
            let identities = keys.identities(name: jid)
            for id in ids where keys.containsSession(name: jid, deviceId: id)
                && identities.first(where: { $0.deviceId == id })?.status.canReceiveMessages == true
            {
                addresses.append(SignalAddress(name: jid, deviceId: id))
            }
        }
        guard !addresses.isEmpty else { throw OMEMOSendFailure.roomNoKeys }

        var outcome: EncryptionResult<Martin.Message, SignalError>?
        module.encode(message: message, forAddresses: addresses) { outcome = $0 }
        guard case .successMessage(let encoded, _) = outcome else { throw OMEMOSendFailure.failed }
        let written = Self.recipientDevices(of: encoded)
        let covered = Set(addresses.filter { written.contains(String($0.deviceId)) }.map(\.name))
        guard !covered.isEmpty else { throw OMEMOSendFailure.failed }

        let hint = Element(name: "encryption", xmlns: Self.encryptionHintNamespace)
        hint.setAttribute("namespace", value: OMEMOModule.XMLNS)
        hint.setAttribute("name", value: "OMEMO")
        encoded.addChild(hint)
        return GroupEncryption(message: encoded, uncovered: others.filter { !covered.contains($0) })
    }

    /// A member's device list, remembered for a short while: several messages in a row ask the same question.
    private func memberDeviceList(of jid: String) async -> DeviceList {
        let cached = stateLock.withLock { () -> DeviceList? in
            guard let entry = memberDevices[jid], Date().timeIntervalSince(entry.date) < 30 else { return nil }
            return entry.devices
        }
        if let cached { return cached }
        let list = await fetchDeviceList(of: jid, timeout: 10)
        if case .failed = list { return list }
        stateLock.withLock { memberDevices[jid] = (list, Date()) }
        return list
    }
}
