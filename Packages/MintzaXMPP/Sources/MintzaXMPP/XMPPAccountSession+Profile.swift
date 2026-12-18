import Foundation
import Martin
import MintzaCore

// Profile, status, account management and archive preferences for the UI.
extension XMPPAccountSession {
    // MARK: Status

    /// Shows `status` to contacts from now on and on every reconnection.
    public func setOwnStatus(_ status: OwnStatus) {
        ownStatus = status
        let show: Presence.Show?
        switch status.availability {
        case .available: show = nil
        case .away: show = .away
        case .doNotDisturb: show = .dnd
        }
        client.module(.presence).setPresence(show: show, status: status.statusText, priority: nil)
    }

    // MARK: Entity time

    /// Whether contacts who see our presence may ask what time it is for us.
    public var sharesTime: Bool {
        get { client.module(MintzaTimeModule.IDENTIFIER).sharesTime }
        set { client.module(MintzaTimeModule.IDENTIFIER).sharesTime = newValue }
    }

    /// The time on a contact's device, or `nil` when they are offline or don't share it.
    public func time(of contact: String) async -> EntityTime? {
        guard let device = presenceStore.bestPresence(for: BareJID(contact), context: client)?.from else { return nil }
        return try? await client.module(MintzaTimeModule.IDENTIFIER).time(of: device)
    }

    // MARK: Profiles

    /// Our own card.
    public func ownCard() async throws -> ContactCard {
        try await loadCard(of: nil)
    }

    /// A contact's card.
    public func card(of contact: String) async throws -> ContactCard {
        try await loadCard(of: Martin.JID(contact))
    }

    private func loadCard(of jid: Martin.JID?) async throws -> ContactCard {
        do {
            return try await client.module(MintzaVCardModule.IDENTIFIER).fetch(from: jid).card
        } catch {
            throw AccountFailure.from(error)
        }
    }

    /// Saves our card, keeping whatever else the server holds in it (such as the picture).
    public func saveOwnCard(_ card: ContactCard) async throws {
        do {
            try await client.module(MintzaVCardModule.IDENTIFIER).publish(card)
        } catch {
            throw AccountFailure.from(error)
        }
    }

    // MARK: Account

    /// Asks the server to change the password. The stored credentials of this session follow, so reconnecting keeps
    /// working; saving the password for the next launch is up to the caller.
    public func changePassword(to newPassword: String) async throws {
        guard let username = BareJID(jid).localPart else { throw AccountFailure.invalidInput }
        do {
            try await client.module(MintzaRegistrationModule.IDENTIFIER).changePassword(username: username, to: newPassword)
        } catch {
            throw AccountFailure.from(error)
        }
        client.connectionConfiguration.credentials = .password(password: newPassword, authenticationName: nil, cache: nil)
    }

    /// Deletes the account on the server for good. The server closes the stream right after answering.
    public func deleteAccountOnServer() async throws {
        do {
            try await client.module(MintzaRegistrationModule.IDENTIFIER).unregister()
        } catch {
            // The stream may close before the confirmation arrives, which means the account is gone.
            if let failure = error as? XMPPError, failure.errorCondition == .remote_server_timeout { return }
            throw AccountFailure.from(error)
        }
    }

    // MARK: Archive preferences

    /// Whether the server lets us choose what it archives.
    public var canSetArchivePolicy: Bool { client.module(.mam).isAvailable }

    /// What the server archives of our conversations.
    public func archivePolicy() async throws -> ArchivePolicy {
        let mam = client.module(.mam)
        guard let version = mam.availableVersions.first else { throw AccountFailure.notOffered }
        do {
            let settings = try await mam.retrieveSettings(version: version)
            return ArchivePolicy(xmppValue: settings.defaultValue.rawValue) ?? .always
        } catch {
            throw AccountFailure.from(error)
        }
    }

    /// Changes the default and keeps the per-contact exceptions the server already has.
    public func setArchivePolicy(_ policy: ArchivePolicy) async throws {
        let mam = client.module(.mam)
        guard let version = mam.availableVersions.first else { throw AccountFailure.notOffered }
        do {
            var settings = try await mam.retrieveSettings(version: version)
            settings.defaultValue = MessageArchiveManagementModule.DefaultValue(rawValue: policy.xmppValue) ?? .always
            _ = try await mam.updateSettings(version: version, settings: settings)
        } catch {
            throw AccountFailure.from(error)
        }
    }
}
