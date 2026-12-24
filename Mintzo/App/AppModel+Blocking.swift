import Foundation
import MintzoCore
import MintzoXMPP

// What the server blocks for us. Everything here needs a live session; demo mode blocks nothing.
extension AppModel {
    // MARK: Blocking

    var supportsBlocking: Bool { session?.capabilities.supportsBlocking == true }
    /// Addresses (or whole domains) the server blocks for us, sorted for display.
    var blockedAddresses: [String] { (session?.blockedJids ?? []).sorted() }

    /// Whether the server blocks this contact, either by address or because it blocks the whole domain.
    func isBlocked(_ jid: String) -> Bool {
        guard let blocked = session?.blockedJids, !blocked.isEmpty else { return false }
        let parsed = MintzoCore.JID(jid)
        return blocked.contains(jid) || parsed.map { blocked.contains($0.bareString) || blocked.contains($0.domain) } == true
    }

    func block(jid: String) async {
        guard let session else { return }
        await perform { try await session.block(jid: jid) }
    }

    func unblock(jid: String) async {
        guard let session else { return }
        await perform { try await session.unblock(jid: jid) }
    }
}
