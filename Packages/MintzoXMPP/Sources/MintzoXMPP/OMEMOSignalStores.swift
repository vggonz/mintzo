import Foundation
import MartinOMEMO
import MintzoCore
import MintzoTLS

// Adapters between libsignal's storage callbacks (synchronous, called from any thread) and the
// database-backed `OMEMOStore` of MintzoCore, which holds the rules.

struct MintzoAESGCMEngine: AES_GCM_Engine {
    func encrypt(iv: Data, key: Data, message: Data, output: UnsafeMutablePointer<Data>?, tag: UnsafeMutablePointer<Data>?) -> Bool {
        guard let sealed = AESGCM.encrypt(iv: iv, key: key, plaintext: message) else { return false }
        output?.pointee = sealed.ciphertext
        tag?.pointee = sealed.tag
        return true
    }

    func decrypt(iv: Data, key: Data, encoded: Data, auth tag: Data?, output: UnsafeMutablePointer<Data>?) -> Bool {
        guard let plain = AESGCM.decrypt(iv: iv, key: key, ciphertext: encoded, tag: tag) else { return false }
        output?.pointee = plain
        return true
    }
}

final class MintzoSignalSessionStore: SignalSessionStoreProtocol {
    private let store: OMEMOStore

    init(store: OMEMOStore) {
        self.store = store
    }

    func sessionRecord(forAddress address: SignalAddress) -> Data? {
        store.sessionRecord(name: address.name, deviceId: address.deviceId)
    }

    func allDevices(for name: String, activeAndTrusted: Bool) -> [Int32] {
        store.sessionDevices(name: name, activeAndTrusted: activeAndTrusted)
    }

    func storeSessionRecord(_ data: Data, forAddress address: SignalAddress) -> Bool {
        store.storeSession(data, name: address.name, deviceId: address.deviceId)
    }

    func containsSessionRecord(forAddress address: SignalAddress) -> Bool {
        store.containsSession(name: address.name, deviceId: address.deviceId)
    }

    func deleteSessionRecord(forAddress address: SignalAddress) -> Bool {
        store.deleteSession(name: address.name, deviceId: address.deviceId)
    }

    func deleteAllSessions(for name: String) -> Bool {
        store.deleteAllSessions(name: name)
    }
}

final class MintzoSignalPreKeyStore: SignalPreKeyStoreProtocol {
    private let store: OMEMOStore
    private let lock = NSLock()
    private var markedForRemoval: [UInt32] = []

    init(store: OMEMOStore) {
        self.store = store
    }

    func currentPreKeyId() -> UInt32 { store.currentPreKeyId() }

    func loadPreKey(withId id: UInt32) -> Data? { store.preKey(id: id) }

    func storePreKey(_ data: Data, withId id: UInt32) -> Bool { store.storePreKey(data, id: id) }

    func containsPreKey(withId id: UInt32) -> Bool { store.preKey(id: id) != nil }

    /// A used key is only queued: it is removed once the message that used it was decrypted, so a failed
    /// decryption does not burn a one-time key the sender will not use again.
    func deletePreKey(withId id: UInt32) -> Bool {
        lock.withLock { markedForRemoval.append(id) }
        return true
    }

    func flushDeletedPreKeys() -> Bool {
        let pending = lock.withLock { () -> [UInt32] in
            defer { markedForRemoval.removeAll() }
            return markedForRemoval
        }
        return pending.filter { store.deletePreKey(id: $0) }.count > 0
    }
}

final class MintzoSignalSignedPreKeyStore: SignalSignedPreKeyStoreProtocol {
    private let store: OMEMOStore

    init(store: OMEMOStore) {
        self.store = store
    }

    func countSignedPreKeys() -> Int { store.signedPreKeyCount() }

    func loadSignedPreKey(withId id: UInt32) -> Data? { store.signedPreKey(id: id) }

    func storeSignedPreKey(_ data: Data, withId id: UInt32) -> Bool { store.storeSignedPreKey(data, id: id) }

    func containsSignedPreKey(withId id: UInt32) -> Bool { store.signedPreKey(id: id) != nil }

    func deleteSignedPreKey(withId id: UInt32) -> Bool { store.deleteSignedPreKey(id: id) }
}

final class MintzoSignalIdentityStore: SignalIdentityKeyStoreProtocol {
    private let store: OMEMOStore

    init(store: OMEMOStore) {
        self.store = store
    }

    func keyPair() -> SignalIdentityKeyPairProtocol? {
        store.identityKeyPair().flatMap { SignalIdentityKeyPair(fromKeyPairData: $0) }
    }

    func localRegistrationId() -> UInt32 { store.registrationId() }

    /// Saves our own identity; the device id of the address is our registration id.
    func save(identity: SignalAddress, key: SignalIdentityKeyProtocol?) -> Bool {
        guard let key, let publicKey = key.publicKey else { return false }
        return store.saveOwnIdentity(
            registrationId: UInt32(bitPattern: identity.deviceId), keyPair: key.serialized(), publicKey: publicKey)
    }

    func isTrusted(identity: SignalAddress, key: SignalIdentityKeyProtocol?) -> Bool {
        isTrusted(identity: identity, publicKeyData: key?.publicKey)
    }

    func save(identity: SignalAddress, publicKeyData: Data?) -> Bool {
        guard let publicKeyData else { return false }
        return store.saveIdentity(name: identity.name, deviceId: identity.deviceId, publicKey: publicKeyData)
    }

    func isTrusted(identity: SignalAddress, publicKeyData: Data?) -> Bool {
        guard let publicKeyData else { return false }
        return store.isTrusted(name: identity.name, deviceId: identity.deviceId, publicKey: publicKeyData)
    }

    func setStatus(_ status: IdentityStatus, forIdentity identity: SignalAddress) -> Bool {
        guard let mapped = OMEMOIdentityStatus(rawValue: status.rawValue) else { return false }
        return store.setStatus(mapped, name: identity.name, deviceId: identity.deviceId)
    }

    func setStatus(active: Bool, forIdentity identity: SignalAddress) -> Bool {
        store.setActive(active, name: identity.name, deviceId: identity.deviceId)
    }

    func identities(forName name: String) -> [Identity] {
        store.identities(name: name).compactMap { identity in
            guard let status = IdentityStatus(rawValue: identity.status.rawValue) else { return nil }
            return Identity(
                address: SignalAddress(name: identity.name, deviceId: identity.deviceId), status: status,
                fingerprint: identity.fingerprint, key: identity.publicKey, own: identity.isOwn)
        }
    }

    func identityFingerprint(forAddress address: SignalAddress) -> String? {
        store.identity(name: address.name, deviceId: address.deviceId)?.fingerprint
    }
}

/// Group sessions (sender keys) are not part of OMEMO.
final class MintzoSignalSenderKeyStore: SignalSenderKeyStoreProtocol {
    func storeSenderKey(_ key: Data, address: SignalAddress?, groupId: String?) -> Bool { false }

    func loadSenderKey(forAddress: SignalAddress?, groupId: String?) -> Data? { nil }
}

/// Key material of one account. Creates the device identity the first time it is used.
final class MintzoSignalStorage: SignalStorage {
    private let keys: OMEMOStore
    // The context owns the storage; a strong reference back would keep both alive forever.
    private weak var signalContext: SignalContext?

    init(keys: OMEMOStore) {
        self.keys = keys
        super.init(
            sessionStore: MintzoSignalSessionStore(store: keys), preKeyStore: MintzoSignalPreKeyStore(store: keys),
            signedPreKeyStore: MintzoSignalSignedPreKeyStore(store: keys),
            identityKeyStore: MintzoSignalIdentityStore(store: keys), senderKeyStore: MintzoSignalSenderKeyStore())
    }

    override func setup(withContext context: SignalContext) {
        signalContext = context
        _ = regenerateKeys(wipe: false)
        super.setup(withContext: context)
    }

    override func regenerateKeys(wipe: Bool = false) -> Bool {
        guard let context = signalContext else { return false }
        if wipe {
            keys.wipe()
        } else {
            // A database that cannot be read must not look like "no identity yet": a new one would orphan every session.
            do {
                if try keys.hasOwnIdentity() { return true }
            } catch {
                return false
            }
        }
        let registrationId = context.generateRegistrationId()
        guard registrationId != 0, let keyPair = SignalIdentityKeyPair.generateKeyPair(context: context) else { return false }
        return identityKeyStore.save(
            identity: SignalAddress(name: keys.ownJid, deviceId: Int32(bitPattern: registrationId)), key: keyPair)
    }
}
