import Foundation

/// What a group chat service says about one of its public rooms once asked directly (XEP-0045 room information,
/// with the extended fields of XEP-0128).
public struct PublicRoomDetails: Sendable, Equatable {
    public var description: String?
    public var subject: String?
    public var occupants: Int?
    public var language: String?
    public var isMembersOnly: Bool
    public var isPasswordProtected: Bool

    public init(
        description: String? = nil, subject: String? = nil, occupants: Int? = nil, language: String? = nil,
        isMembersOnly: Bool = false, isPasswordProtected: Bool = false
    ) {
        self.description = description
        self.subject = subject
        self.occupants = occupants
        self.language = language
        self.isMembersOnly = isMembersOnly
        self.isPasswordProtected = isPasswordProtected
    }

    /// Every room in the directory is listed, so an open one is a channel.
    public var kind: RoomKind { RoomKind.classify(isMembersOnly: isMembersOnly, isListed: true) }

    /// Reads a room's answer: its features and the fields of its information form, by field name.
    public static func parse(features: [String], fields: [String: [String]]) -> PublicRoomDetails {
        func text(_ name: String) -> String? {
            let value = fields[name]?.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        let advertised = Set(features)
        return PublicRoomDetails(
            description: text("muc#roominfo_description"),
            subject: text("muc#roominfo_subject"),
            occupants: text("muc#roominfo_occupants").flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil },
            language: text("muc#roominfo_lang"),
            isMembersOnly: advertised.contains("muc_membersonly"),
            isPasswordProtected: advertised.contains("muc_passwordprotected"))
    }
}

/// A public room as a group chat service lists it.
public struct PublicRoom: Sendable, Equatable, Identifiable {
    public var jid: String
    /// The name exactly as the service listed it, which some services follow with the number of people in the room.
    public var listedName: String?
    /// Known once the room was asked about itself.
    public var details: PublicRoomDetails?

    public var id: String { jid }

    public init(jid: String, listedName: String? = nil, details: PublicRoomDetails? = nil) {
        self.jid = jid
        self.listedName = listedName
        self.details = details
    }

    private var splitName: (title: String, count: Int?)? {
        listedName.map(RoomBrowse.splitListedName)
    }

    /// The room's name, or the first part of its address when the service lists none.
    public var title: String {
        if let title = splitName?.title, !title.isEmpty { return title }
        return jid.split(separator: "@", maxSplits: 1).first.map(String.init) ?? jid
    }

    /// How many people are in the room, from what the room said or, failing that, from the listing.
    public var occupants: Int? { details?.occupants ?? splitName?.count }
}

public enum RoomBrowse {
    /// Rooms asked for at a time, and the most that are loaded for one service.
    public static let pageSize = 100
    public static let maxRooms = 5000

    /// The address of the service to browse from what was typed: a domain, an `xmpp:` link, or the address of a room
    /// (whose service is the part after the `@`). `nil` when it is not a usable address.
    public static func serviceAddress(from input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = XMPPLink.parse(text) {
            text = link.jid
        } else {
            if text.lowercased().hasPrefix("xmpp:") { text = String(text.dropFirst(5)) }
            if text.hasPrefix("//") { text = String(text.dropFirst(2)) }
        }
        if let query = text.firstIndex(of: "?") { text = String(text[..<query]) }
        if let slash = text.firstIndex(of: "/") { text = String(text[..<slash]) }
        if let at = text.lastIndex(of: "@") { text = String(text[text.index(after: at)...]) }
        guard !text.isEmpty, !text.contains(where: \.isWhitespace), let jid = JID(local: nil, domain: text) else {
            return nil
        }
        return jid.domain
    }

    /// Splits a listed name such as `Garden chat (12)` into its title and the number of people.
    public static func splitListedName(_ name: String) -> (title: String, count: Int?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "("), open != trimmed.startIndex else {
            return (trimmed, nil)
        }
        let digits = trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]
        let before = trimmed[..<open]
        guard before.last == " ", !digits.isEmpty, digits.count <= 6, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
            let count = Int(digits)
        else { return (trimmed, nil) }
        let title = before.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? (trimmed, nil) : (title, count)
    }

    /// Whether a room matches what was typed: every word has to be in its name, address, description, subject or
    /// language, ignoring case and accents.
    public static func matches(_ room: PublicRoom, query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return true }
        let haystack = [room.title, room.jid, room.details?.description, room.details?.subject, room.details?.language]
            .compactMap { $0 }.joined(separator: "\n")
        return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// The busiest rooms first, rooms whose size is unknown after those, then by name.
    public static func sorted(_ rooms: [PublicRoom]) -> [PublicRoom] {
        rooms.sorted { lhs, rhs in
            switch (lhs.occupants, rhs.occupants) {
            case let (a?, b?) where a != b: return a > b
            case (.some, .none): return true
            case (.none, .some): return false
            default: break
            }
            let order = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            return order == .orderedSame ? lhs.jid < rhs.jid : order == .orderedAscending
        }
    }

    /// Adds a page to what is already loaded: a room listed twice keeps what was learned about it, and the total
    /// never passes the limit.
    public static func merged(_ loaded: [PublicRoom], with page: [PublicRoom]) -> [PublicRoom] {
        var result = loaded
        var seen = Set(loaded.map(\.jid))
        for room in page where result.count < maxRooms && seen.insert(room.jid).inserted {
            result.append(room)
        }
        return result
    }

    /// The marker to ask the next page after (XEP-0059), or `nil` when the listing is complete. A service that does
    /// not page answers everything at once with no marker.
    public static func nextPageMarker(
        requested: Int, received: Int, last: String?, previous: String?, total: Int?, loaded: Int
    ) -> String? {
        guard let last, !last.isEmpty, last != previous, received > 0, loaded < maxRooms else { return nil }
        // With the total known, a service that gives fewer rooms per page than asked for is still followed.
        if let total { return loaded < total ? last : nil }
        return received >= requested ? last : nil
    }
}
