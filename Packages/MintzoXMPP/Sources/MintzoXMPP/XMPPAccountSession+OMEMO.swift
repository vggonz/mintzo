import Foundation
import Martin
import MintzoCore

// End-to-end encryption (OMEMO) for the UI.
extension XMPPAccountSession {
    /// Whether this device could set up OMEMO at all.
    public var supportsOMEMO: Bool { omemo != nil }

    /// Whether the contact can receive OMEMO messages. Cached for a few minutes; `refresh` asks again.
    public func omemoStatus(of jid: String, refresh: Bool = false) async -> OMEMOPeerStatus {
        guard let omemo, status == .connected else { return .unknown }
        return await omemo.status(of: jid, refresh: refresh)
    }

    /// Turns encryption on for a conversation the user has not decided about, as soon as the contact is known to
    /// publish OMEMO devices. Waits briefly for our own keys to be published so that replies can be encrypted too.
    @discardableResult
    public func resolveEncryption(conversationId: Int64, jid: String) async -> OMEMOPeerStatus {
        guard let omemo else { return .unavailable }
        let peerStatus = await omemoStatus(of: jid)
        if peerStatus == .available {
            _ = await omemo.waitUntilReady(timeout: 5)
            do {
                _ = try await store.enableOMEMOIfUndecided(conversationId: conversationId)
            } catch {
                record("Could not switch encryption on for a chat: \(error.localizedDescription)")
            }
        }
        return peerStatus
    }

    /// Whether a group can carry encrypted messages: only private groups that show who is in them. `unknown` until
    /// the group has said what it is like.
    public func groupEncryptionStatus(of room: String) -> OMEMOPeerStatus {
        guard omemo != nil else { return .unavailable }
        return rooms.encryptionSupport(of: room)
    }

    /// The same as `resolveEncryption`, for a group: switches encryption on for one the user has not decided about
    /// when it allows it. Asks the group again when it has not been read yet.
    @discardableResult
    public func resolveGroupEncryption(conversationId: Int64, room: String) async -> OMEMOPeerStatus {
        guard let omemo else { return .unavailable }
        if rooms.encryptionSupport(of: room) == .unknown, rooms.info(for: room).isJoined {
            await rooms.refreshFeatures(of: room)
        }
        let support = rooms.encryptionSupport(of: room)
        if support == .available {
            _ = await omemo.waitUntilReady(timeout: 5)
            do {
                _ = try await store.enableOMEMOIfUndecided(conversationId: conversationId, includingGroups: true)
            } catch {
                record("Could not switch encryption on for a group: \(error.localizedDescription)")
            }
        }
        return support
    }

    /// The identity of this device.
    public func ownOMEMOIdentity() -> OMEMOIdentity? {
        omemo?.keys.identities(name: OMEMOAddress.bare(jid)).first { $0.isOwn }
    }

    /// Our other devices and the contact's devices, as known after asking their servers.
    public func omemoIdentities(of jid: String, refresh: Bool = true) async -> [OMEMOIdentity] {
        guard let omemo else { return [] }
        if refresh, status == .connected { return await omemo.refreshIdentities(of: jid) }
        return omemo.keys.identities(name: jid)
    }

    /// Changes how much a device is trusted. Untrusted devices no longer receive our messages.
    @discardableResult
    public func setOMEMOTrust(_ trust: OMEMOTrust, jid: String, deviceId: Int32) -> Bool {
        omemo?.keys.setTrust(trust, name: jid, deviceId: deviceId) ?? false
    }

    /// Takes one of our other devices off our published list and forgets its keys. Throws `OMEMODeviceFailure`.
    public func removeOwnOMEMODevice(deviceId: Int32) async throws {
        guard let omemo, status == .connected else { throw OMEMODeviceFailure.offline }
        try await omemo.removeOwnDevice(deviceId)
    }

    /// Forgets the keys of a device that is no longer published (its owner got rid of it). A device that still is
    /// published would only come back, so those are left alone.
    @discardableResult
    public func forgetOMEMODevice(jid: String, deviceId: Int32) -> Bool {
        guard let omemo, let device = omemo.keys.identity(name: jid, deviceId: deviceId), !device.status.isActive else {
            return false
        }
        return omemo.keys.deleteIdentity(name: jid, deviceId: deviceId)
    }
}

enum OMEMOAddress {
    static func bare(_ jid: String) -> String { BareJID(jid).stringValue }
}
