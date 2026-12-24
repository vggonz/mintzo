import Foundation
import MintzoCore
import MintzoXMPP

// The roster: adding, naming and removing contacts and answering their requests. Everything here needs a live
// session; demo mode answers "not offered".
extension AppModel {
    // MARK: Contacts

    var subscriptionRequests: [String] { session?.subscriptionRequests ?? [] }

    /// Adds the address to the roster. Returns whether it worked; failures are shown to the user.
    @discardableResult
    func addContact(jid: String, name: String? = nil) async -> Bool {
        guard let session else { return false }
        var succeeded = false
        await perform {
            try await session.addContact(jid: jid, name: name)
            succeeded = true
        }
        return succeeded
    }

    func acceptSubscriptionRequest(from jid: String) async {
        guard let session else { return }
        await perform { try await session.acceptSubscriptionRequest(from: jid) }
    }

    func declineSubscriptionRequest(from jid: String) async {
        guard let session else { return }
        await perform { try await session.declineSubscriptionRequest(from: jid) }
    }

    func removeContact(jid: String) async {
        guard let session else { return }
        let removed = await perform { try await session.removeContact(jid: jid) }
        if removed { ConversationDonor.forget(jid: jid) }
    }

    /// The contact book as the screens list it: the roster plus ourselves, so the chat with oneself is one more
    /// entry. We are never added to the roster; this entry only exists here.
    var addressBook: [Contact] {
        guard !isDemo else { return contacts }
        let own = Contact(accountId: accountId, jid: myJid, name: ownName, subscription: .both)
        return (contacts.filter { $0.jid != myJid } + [own]).sortedByName()
    }

    /// The name the user gave the contact, if any (what the roster holds, as opposed to what they publish).
    func rosterName(of jid: String) -> String? {
        let name = storedContacts.first { $0.jid == jid }?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    func isRosterContact(_ jid: String) -> Bool {
        storedContacts.contains { $0.jid == jid }
    }

    /// Names the contact. A blank name goes back to the one they publish. Returns whether it worked; failures are
    /// shown to the user.
    @discardableResult
    func renameContact(jid: String, name: String?) async -> Bool {
        guard let session else { return false }
        do {
            try await session.setContactName(jid: jid, name: name)
            return true
        } catch is CancellationError {
        } catch {
            errorMessage = accountErrorText(error)
        }
        return false
    }

    /// The name the person publishes for themselves, asked of their server now.
    func publishedName(of jid: String) async -> String? {
        await session?.publishedName(of: jid)
    }
}
