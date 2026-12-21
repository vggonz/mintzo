import Foundation

/// A person from the device's address book who has at least one XMPP address.
public struct DeviceContact: Sendable, Equatable, Identifiable {
    /// The address book's own identifier for the person.
    public let id: String
    public let name: String
    public let jids: [String]

    public init(id: String, name: String, jids: [String]) {
        self.id = id
        self.name = name
        self.jids = jids
    }
}

/// One address of a person from the address book, ready to be offered as a suggestion.
public struct DeviceContactSuggestion: Sendable, Equatable, Identifiable {
    public let name: String
    public let jid: String

    public var id: String { jid }

    public init(name: String, jid: String) {
        self.name = name
        self.jid = jid
    }

    /// Every address of the given people, in alphabetical order of name. A search keeps the ones whose name or address
    /// contains the text; addresses in `excluding` (such as people already in the roster) are left out.
    public static func suggestions(
        from contacts: [DeviceContact], matching query: String = "", excluding: Set<String> = []
    ) -> [DeviceContactSuggestion] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ contact: DeviceContact, _ jid: String) -> Bool {
            query.isEmpty
                || contact.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || jid.range(of: query, options: .caseInsensitive) != nil
        }
        var seen = excluding
        var found: [DeviceContactSuggestion] = []
        for contact in contacts {
            for jid in contact.jids where !seen.contains(jid) && matches(contact, jid) {
                seen.insert(jid)
                found.append(DeviceContactSuggestion(name: contact.name, jid: jid))
            }
        }
        return found.sorted { lhs, rhs in
            let order = lhs.name.compare(rhs.name, options: [.caseInsensitive, .diacriticInsensitive])
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.jid < rhs.jid
        }
    }
}

/// Finds XMPP addresses among what the address book stores for a person: messaging addresses filed under a Jabber
/// service, and `xmpp:` links.
public enum DeviceContactAddresses {
    /// Names under which address books file an XMPP address, compared without case.
    private static let services: Set<String> = ["jabber", "xmpp", "googletalk", "google talk"]

    /// The person, or nil when nothing in their card is an XMPP address.
    public static func contact(
        id: String, name: String, instantMessages: [(service: String, username: String)], urls: [String]
    ) -> DeviceContact? {
        let jids = jids(instantMessages: instantMessages, urls: urls)
        guard !jids.isEmpty else { return nil }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return DeviceContact(id: id, name: name.isEmpty ? jids[0] : name, jids: jids)
    }

    /// The distinct bare addresses found, in the order they appear.
    public static func jids(instantMessages: [(service: String, username: String)], urls: [String]) -> [String] {
        var found: [String] = []
        func add(_ jid: String?) {
            if let jid, !found.contains(jid) { found.append(jid) }
        }
        for entry in instantMessages
        where services.contains(entry.service.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            add(address(from: entry.username))
        }
        for url in urls { add(address(fromLink: url)) }
        return found
    }

    /// The address in an `xmpp:` link such as `xmpp:romeo@example.net?message`, or nil for any other link.
    static func address(fromLink link: String) -> String? {
        XMPPLink.parse(link).flatMap { address(from: $0.jid) }
    }

    /// A bare address from what was typed, or nil when it is not one.
    static func address(from text: String) -> String? {
        guard let jid = try? LoginAddress.parse(text), let local = jid.local, !local.isEmpty else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-."))
        guard jid.domain.contains("."), jid.domain.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return jid.bareString
    }
}
