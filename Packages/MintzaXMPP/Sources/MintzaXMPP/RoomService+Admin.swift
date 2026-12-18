import Foundation
import Martin
import MintzaCore

// Running a group: its settings, who belongs to it, who is removed from it, and closing it (XEP-0045 §9, §10).
// The room decides what we may do; the checks here only avoid asking for what cannot work.
extension RoomService {
    /// The settings the room's owners can change. Settings the server does not offer are `nil`.
    public func settings(of room: String) async throws -> RoomSettings {
        guard isConnected else { throw RoomError.offline }
        guard info(for: room).canConfigure else { throw RoomError.notAllowed }
        do {
            let config = try await Self.fetchConfiguration(client.module(.muc), room: Martin.JID(room))
            return Self.settings(from: config)
        } catch {
            throw Self.adminError(error)
        }
    }

    /// Applies the settings that differ from `original`, which is what `settings(of:)` returned when editing began.
    /// Settings the server does not offer are left alone.
    public func saveSettings(_ settings: RoomSettings, replacing original: RoomSettings, in room: String) async throws {
        guard isConnected else { throw RoomError.offline }
        guard info(for: room).canConfigure else { throw RoomError.notAllowed }
        var wanted = settings.trimmed
        if !wanted.isValid { wanted.name = original.name }

        let muc = client.module(.muc)
        let jid = Martin.JID(room)
        let config: RoomConfig
        do {
            config = try await Self.fetchConfiguration(muc, room: jid)
        } catch {
            throw Self.adminError(error)
        }
        var changed = false
        func apply<Value: Equatable>(_ field: String, _ new: Value?, _ old: Value?, _ set: (Value) -> Void) {
            guard let new, new != old, config.hasField(for: "muc#roomconfig_" + field) else { return }
            set(new)
            changed = true
        }
        apply("roomname", wanted.name, original.name) { config.name = $0 }
        apply("roomdesc", wanted.description, original.description) { config.desc = $0 }
        apply("membersonly", wanted.isMembersOnly, original.isMembersOnly) { config.membersOnly = $0 }
        apply("publicroom", wanted.isListed, original.isListed) { config.publicRoom = $0 }
        apply("persistentroom", wanted.isPersistent, original.isPersistent) { config.persistentRoom = $0 }
        apply("allowinvites", wanted.membersMayInvite, original.membersMayInvite) { config.allowInvites = $0 }
        apply("changesubject", wanted.membersMayChangeSubject, original.membersMayChangeSubject) { config.changeSubject = $0 }
        apply("moderatedroom", wanted.isModerated, original.isModerated) { config.moderatedRoom = $0 }
        apply("whois", wanted.showsAddressesToEveryone, original.showsAddressesToEveryone) {
            config.whois = $0 ? RoomConfig.WhoisEnum.anyone : RoomConfig.WhoisEnum.moderators
        }
        guard changed else { return }

        do {
            try await Self.submit(muc, room: jid, configuration: config)
        } catch {
            throw Self.adminError(error)
        }
        recipientCache[room] = nil
        await refreshFeatures(of: room)
        if let name = wanted.name, name != original.name { await rename(room, to: name) }
    }

    /// Everybody the room remembers by address: owners, admins, members and people it banned. A list the room
    /// won't give us is left out; asking fails only when it gave us none.
    public func members(of room: String) async throws -> [RoomMember] {
        guard isConnected else { throw RoomError.offline }
        guard info(for: room).isJoined else { throw RoomError.notJoined }
        let module = try adminModule()
        let jid = Martin.JID(room)
        var members: [RoomMember] = []
        var firstFailure: Error?
        var answered = false
        for affiliation in [RoomAffiliation.owner, .admin, .member, .outcast] {
            do {
                let list = try await module.affiliates(of: jid, affiliation: affiliation.rawValue)
                answered = true
                members += list.map {
                    RoomMember(jid: RoomDirectory.normalized($0.jid), affiliation: affiliation, nickname: $0.nickname)
                }
            } catch {
                firstFailure = firstFailure ?? error
            }
        }
        if !answered, let firstFailure { throw Self.adminError(firstFailure) }
        return members.sorted {
            $0.affiliation.rank != $1.affiliation.rank ? $0.affiliation.rank > $1.affiliation.rank : $0.jid < $1.jid
        }
    }

    /// Changes what a person may do in the room for good. `address` may be a person who is not in it now.
    /// Admins can only add members and ban or forget people; making somebody an admin or owner takes an owner.
    public func setAffiliation(
        _ affiliation: RoomAffiliation, of address: String, reason: String? = nil, in room: String
    ) async throws {
        guard isConnected else { throw RoomError.offline }
        let current = info(for: room)
        guard current.isJoined else { throw RoomError.notJoined }
        guard current.canManageMembers, current.rank == .owner || affiliation.rank < .admin else {
            throw RoomError.notAllowed
        }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = MintzaCore.JID(trimmed), target.local != nil else { throw RoomError.invalidAddress }
        do {
            try await adminModule().setAffiliation(
                of: target.bareString.lowercased(), to: affiliation.rawValue, reason: reason, in: Martin.JID(room))
        } catch {
            throw Self.adminError(error)
        }
        recipientCache[room] = nil
    }

    /// Removes somebody who is in the room now; they may come back. Use `setAffiliation(.outcast, …)` to keep them out.
    public func remove(nickname: String, reason: String? = nil, from room: String) async throws {
        guard isConnected else { throw RoomError.offline }
        let current = info(for: room)
        guard current.isJoined else { throw RoomError.notJoined }
        guard current.canRemoveOccupants else { throw RoomError.notAllowed }
        do {
            try await adminModule().kick(nickname: nickname, reason: reason, from: Martin.JID(room))
        } catch {
            throw Self.adminError(error)
        }
    }

    /// Closes the room for everybody and forgets it here. This cannot be undone.
    public func destroy(room address: String) async throws {
        let room = try Self.normalize(address)
        guard isConnected else { throw RoomError.offline }
        guard info(for: room).canConfigure else { throw RoomError.notAllowed }
        let muc = client.module(.muc)
        guard let martinRoom = muc.roomManager.room(for: client, with: BareJID(room)) else { throw RoomError.notJoined }
        do {
            try await muc.destroy(room: martinRoom)
        } catch {
            throw Self.adminError(error)
        }
        try await leave(room: room)
    }

    // MARK: Helpers

    private func adminModule() throws -> MintzaMucModule {
        guard let module = client.module(.muc) as? MintzaMucModule else { throw RoomError.failed("Groups are not available.") }
        return module
    }

    /// Keeps the stored room, its bookmark and what we show in step with a new name.
    private func rename(_ room: String, to name: String) async {
        update(room) { $0.features.name = name }
        guard var record = try? await store.room(accountId: accountId, jid: room) else { return }
        record.name = name
        do {
            try await store.saveRoom(record)
            publishBookmark(record)
        } catch {
            log("Could not remember the new name of \(room): \(error.localizedDescription)")
        }
    }

    nonisolated static func settings(from config: RoomConfig) -> RoomSettings {
        func offered(_ field: String) -> Bool { config.hasField(for: "muc#roomconfig_" + field) }
        var settings = RoomSettings()
        if offered("roomname") { settings.name = config.name ?? "" }
        if offered("roomdesc") { settings.description = config.desc ?? "" }
        if offered("membersonly") { settings.isMembersOnly = config.membersOnly ?? false }
        if offered("publicroom") { settings.isListed = config.publicRoom ?? false }
        if offered("persistentroom") { settings.isPersistent = config.persistentRoom ?? false }
        if offered("allowinvites") { settings.membersMayInvite = config.allowInvites ?? false }
        if offered("changesubject") { settings.membersMayChangeSubject = config.changeSubject ?? false }
        if offered("moderatedroom") { settings.isModerated = config.moderatedRoom ?? false }
        if offered("whois") { settings.showsAddressesToEveryone = config.whois == .anyone }
        return settings
    }

    /// What the room's refusal means for the person using the app.
    nonisolated static func adminError(_ error: Error) -> Error {
        if error is RoomError { return error }
        guard let error = error as? XMPPError else { return RoomError.failed(error.localizedDescription) }
        switch error.errorCondition {
        case .forbidden, .not_allowed, .not_authorized, .registration_required: return RoomError.notAllowed
        default: return RoomError.failed(error.message ?? error.localizedDescription)
        }
    }
}
