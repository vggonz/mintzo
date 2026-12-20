import Foundation
import Martin
import MintzoCore

// Profile, status, account management and archive preferences for the UI.
extension XMPPAccountSession {
    // MARK: Status

    /// Shows `status` to contacts from now on and on every reconnection.
    public func setOwnStatus(_ status: OwnStatus) {
        ownStatus = status
        publishPresence()
    }

    /// Whether contacts may see since when we have been away from the app (XEP-0319). Off by default; nothing about
    /// our use of the app is sent while it is off.
    public func setSharesLastSeen(_ shares: Bool) {
        guard shares != sharesLastSeen else { return }
        sharesLastSeen = shares
        publishPresence()
    }

    /// Sends our presence (and keeps it for every reconnection): the status, and while the app is away and sharing is on,
    /// the time it was left. The time is fixed, so it stays true while the app is suspended and sends nothing.
    func publishPresence() {
        let show: Presence.Show?
        switch ownStatus.availability {
        case .available: show = nil
        case .away: show = .away
        case .doNotDisturb: show = .dnd
        }
        var extras: [Element]?
        if sharesLastSeen, !isAppActive, let idleSince {
            let idle = Element(name: "idle", xmlns: IdleTime.namespace)
            idle.attribute("since", newValue: IdleTime.timestamp(idleSince))
            extras = [idle]
        }
        client.module(.presence).setPresence(
            show: show, status: ownStatus.statusText, priority: nil, additionalElements: extras)
    }

    // MARK: Entity time

    /// Whether contacts who see our presence may ask what time it is for us.
    public var sharesTime: Bool {
        get { client.module(MintzoTimeModule.IDENTIFIER).sharesTime }
        set { client.module(MintzoTimeModule.IDENTIFIER).sharesTime = newValue }
    }

    /// The time on a contact's device, or `nil` when they are offline or don't share it.
    public func time(of contact: String) async -> EntityTime? {
        guard let device = presenceStore.bestPresence(for: BareJID(contact), context: client)?.from else { return nil }
        return try? await client.module(MintzoTimeModule.IDENTIFIER).time(of: device)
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
            return try await client.module(MintzoVCardModule.IDENTIFIER).fetch(from: jid).card
        } catch {
            throw AccountFailure.from(error)
        }
    }

    /// Saves our card, keeping whatever else the server holds in it (such as the picture).
    public func saveOwnCard(_ card: ContactCard) async throws {
        do {
            try await client.module(MintzoVCardModule.IDENTIFIER).publish(card)
        } catch {
            throw AccountFailure.from(error)
        }
        await peerNames.ownCardSaved(card.trimmed)
    }

    // MARK: Account

    /// Asks the server to change the password. The stored credentials of this session follow, so reconnecting keeps
    /// working; saving the password for the next launch is up to the caller.
    public func changePassword(to newPassword: String) async throws {
        guard let username = BareJID(jid).localPart else { throw AccountFailure.invalidInput }
        do {
            try await client.module(MintzoRegistrationModule.IDENTIFIER).changePassword(username: username, to: newPassword)
        } catch {
            throw AccountFailure.from(error)
        }
        client.connectionConfiguration.credentials = .password(password: newPassword, authenticationName: nil, cache: nil)
    }

    /// Deletes the account on the server for good. Local data may only go once the server has confirmed it.
    ///
    /// The server answers and then closes the stream. When the answer doesn't arrive (the stream closed first, or the
    /// network dropped), the account is only taken as gone once signing in again is refused.
    public func deleteAccountOnServer() async throws {
        do {
            try await client.module(MintzoRegistrationModule.IDENTIFIER).unregister()
            return
        } catch {
            guard let failure = error as? XMPPError, failure.errorCondition == .remote_server_timeout else {
                throw AccountFailure.from(error)
            }
        }
        for _ in 0..<40 {
            if case .failed(.authenticationFailed) = status { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
        throw AccountFailure.unconfirmed
    }

    // MARK: Archive preferences

    /// Whether the server lets us choose what it archives.
    public var canSetArchivePolicy: Bool { client.module(.mam).isAvailable }

    /// What the server archives of our conversations.
    public func archivePolicy() async throws -> ArchivePolicy {
        guard let namespace = client.module(.mam).availableVersions.first?.rawValue else { throw AccountFailure.notOffered }
        do {
            let value = try await client.module(MintzoArchivePrefsModule.IDENTIFIER).defaultValue(namespace: namespace)
            return ArchivePolicy(xmppValue: value) ?? .always
        } catch {
            throw AccountFailure.from(error)
        }
    }

    /// Changes the default and keeps the per-contact exceptions the server already has.
    public func setArchivePolicy(_ policy: ArchivePolicy) async throws {
        guard let namespace = client.module(.mam).availableVersions.first?.rawValue else { throw AccountFailure.notOffered }
        do {
            try await client.module(MintzoArchivePrefsModule.IDENTIFIER).setDefault(policy.xmppValue, namespace: namespace)
        } catch {
            throw AccountFailure.from(error)
        }
    }
}
