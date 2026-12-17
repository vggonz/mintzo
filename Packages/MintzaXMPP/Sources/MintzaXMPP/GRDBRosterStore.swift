import Foundation
import Martin
import MintzaCore
import os

/// Roster store (RFC 6121) backed by the app database, so contacts show up instantly on launch
/// and stale entries are removed when the server's roster is fetched.
///
/// Martin calls these methods synchronously from its own queues, hence the blocking `ChatStore` variants.
final class GRDBRosterStore: RosterStore {
    typealias RosterItem = RosterItemBase

    private let store: MintzaCore.ChatStore
    private let accountId: Int64
    private let logger = Logger(subsystem: "com.denibol.mintza", category: "roster")
    private let lock = NSLock()
    // Not persisted on purpose: a fresh process always asks for the full roster.
    private var rosterVersion: String?

    init(store: MintzaCore.ChatStore, accountId: Int64) {
        self.store = store
        self.accountId = accountId
    }

    func clear(for context: Context) {
        setVersion(nil)
        do {
            try store.deleteAllContactsBlocking(accountId: accountId)
        } catch {
            logger.error("Could not clear contacts: \(error.localizedDescription, privacy: .public)")
        }
    }

    func items(for context: Context) -> [RosterItemBase] {
        do {
            return try store.contactsBlocking(accountId: accountId).map(Self.makeItem)
        } catch {
            logger.error("Could not read contacts: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func item(for context: Context, jid: Martin.JID) -> RosterItemBase? {
        do {
            return try store.contactBlocking(accountId: accountId, jid: jid.bareJid.stringValue).map(Self.makeItem)
        } catch {
            logger.error("Could not read contact: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func updateItem(
        for context: Context, jid: Martin.JID, name: String?, subscription: RosterItemSubscription,
        groups: [String], ask: Bool, annotations: [RosterItemAnnotation]
    ) {
        let contact = Contact(
            accountId: accountId, jid: jid.bareJid.stringValue, name: name,
            subscription: ContactSubscription(rawValue: subscription.rawValue) ?? .none,
            ask: ask, groups: groups)
        do {
            try store.upsertContactBlocking(contact)
        } catch {
            logger.error("Could not save contact: \(error.localizedDescription, privacy: .public)")
        }
    }

    func deleteItem(for context: Context, jid: Martin.JID) {
        do {
            try store.deleteContactBlocking(accountId: accountId, jid: jid.bareJid.stringValue)
        } catch {
            logger.error("Could not delete contact: \(error.localizedDescription, privacy: .public)")
        }
    }

    func version(for context: Context) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return rosterVersion
    }

    func set(version: String?, for context: Context) {
        setVersion(version)
    }

    func initialize(context: Context) {}

    func deinitialize(context: Context) {}

    private func setVersion(_ version: String?) {
        lock.lock()
        rosterVersion = version
        lock.unlock()
    }

    private static func makeItem(_ contact: Contact) -> RosterItemBase {
        RosterItemBase(
            jid: Martin.JID(contact.jid), name: contact.name,
            subscription: RosterItemSubscription(rawValue: contact.subscription.rawValue) ?? .none,
            groups: contact.groups, ask: contact.ask, annotations: [])
    }
}
