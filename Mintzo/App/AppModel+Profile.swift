import Foundation
import MintzoCore
import MintzoXMPP

// Status, profiles and account management for the screens. Everything here needs a live session; demo mode answers
// "not offered".
extension AppModel {
    // MARK: Status

    var canSetStatus: Bool { session != nil }

    /// What contacts see of us. Kept across launches and sent again after every reconnection.
    var ownStatus: OwnStatus { session?.ownStatus ?? OwnStatus() }

    func setOwnStatus(_ status: OwnStatus) {
        Preferences.ownStatus = status
        session?.setOwnStatus(status)
    }

    /// What a contact says about themselves; `nil` while they are offline or the stream is down.
    func presence(of jid: String) -> ContactPresence? {
        guard let session else {
            return DemoSeeder.onlineJids.contains(jid) ? ContactPresence(availability: .available, status: nil) : nil
        }
        return session.status == .connected ? session.contactPresence[jid] : nil
    }

    /// Applies what was stored: the status, whether to answer time requests and whether to share the last-seen time.
    func applyProfileSettings() {
        session?.setOwnStatus(Preferences.ownStatus)
        session?.sharesTime = Preferences.sharesLocalTime
        session?.setSharesLastSeen(Preferences.sharesLastSeen)
    }

    func applyTimeSharing() {
        session?.sharesTime = Preferences.sharesLocalTime
    }

    func applyLastSeenSharing() {
        session?.setSharesLastSeen(Preferences.sharesLastSeen)
    }

    // MARK: Profiles

    var supportsProfiles: Bool { session?.capabilities.supportsVCard == true }

    func ownCard() async throws -> ContactCard {
        guard let session else { throw AccountFailure.notOffered }
        return try await session.ownCard()
    }

    func saveOwnCard(_ card: ContactCard) async throws {
        guard let session else { throw AccountFailure.notOffered }
        try await session.saveOwnCard(card)
    }

    func card(of jid: String) async throws -> ContactCard {
        guard let session else { throw AccountFailure.notOffered }
        return try await session.card(of: jid)
    }

    func time(of jid: String) async -> EntityTime? {
        await session?.time(of: jid)
    }

    // MARK: Account

    var supportsAccountManagement: Bool { session?.capabilities.supportsRegistration == true }

    func changePassword(to newPassword: String) async throws {
        guard let session else { throw AccountFailure.notOffered }
        try await session.changePassword(to: newPassword)
        do {
            try CredentialVault.save(newPassword, for: myJid)
        } catch {
            errorMessage = String(
                localized: "The password was changed, but it couldn't be saved in the Keychain (\(error.localizedDescription)). You'll need to sign in again next time.")
        }
    }

    // MARK: Archive preferences

    var canSetArchivePolicy: Bool {
        guard let session else { return false }
        return session.status == .connected && session.canSetArchivePolicy
    }

    func archivePolicy() async throws -> ArchivePolicy {
        guard let session else { throw AccountFailure.notOffered }
        return try await session.archivePolicy()
    }

    func setArchivePolicy(_ policy: ArchivePolicy) async throws {
        guard let session else { throw AccountFailure.notOffered }
        try await session.setArchivePolicy(policy)
    }
}
