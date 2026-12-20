import Foundation

/// How the user shows up to contacts (RFC 6121 `<show/>`). "Available" is sent without a `<show/>`.
public enum Availability: String, CaseIterable, Sendable, Codable {
    case available
    case away
    case doNotDisturb

    /// The value of `<show/>`, `nil` for available.
    public var show: String? {
        switch self {
        case .available: nil
        case .away: "away"
        case .doNotDisturb: "dnd"
        }
    }

    /// Reads a received `<show/>`. "chat" means ready to talk, so it counts as available; "xa" is a longer away.
    public init(show: String?) {
        switch show {
        case "away", "xa": self = .away
        case "dnd": self = .doNotDisturb
        default: self = .available
        }
    }
}

/// What a contact's best online resource says about them.
public struct ContactPresence: Sendable, Equatable {
    public var availability: Availability
    public var status: String?
    /// When the contact stopped using their client while staying connected (XEP-0319); `nil` while they are active or
    /// don't say.
    public var idleSince: Date?

    public init(availability: Availability, status: String?, idleSince: Date? = nil) {
        self.availability = availability
        self.status = status.flatMap(Self.cleaned)
        self.idleSince = idleSince
    }

    /// Status text is free text from another person: trimmed, one line, bounded.
    static func cleaned(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return String(line.prefix(200))
    }
}

/// The time a client reports in presence for how long it has been idle (XEP-0319, `urn:xmpp:idle:1`).
public enum IdleTime {
    public static let namespace = "urn:xmpp:idle:1"

    /// Longest a connected client is believed to have been idle. Older values are more likely wrong than true.
    static let longestPlausible: TimeInterval = 30 * 24 * 3600
    /// How far ahead of our clock a value may be before it is ignored; a little is clock skew.
    static let clockSkew: TimeInterval = 300

    /// Reads the `since` attribute (a XEP-0082 date and time). Dates that make no sense, such as one far in the future or
    /// a month old, give `nil`; one slightly ahead of our clock counts as `now`.
    public static func parse(_ value: String?, now: Date = Date()) -> Date? {
        guard let value, value.count <= 40 else { return nil }
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = plain.date(from: value) ?? fractional.date(from: value) else { return nil }
        if date > now.addingTimeInterval(clockSkew) { return nil }
        if now.timeIntervalSince(date) > longestPlausible { return nil }
        return min(date, now)
    }

    /// The `since` value for a moment: UTC, to the second.
    public static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

/// The user's own status: availability plus an optional message.
public struct OwnStatus: Sendable, Equatable, Codable {
    public static let maxMessageLength = 100

    public var availability: Availability
    public var message: String

    public init(availability: Availability = .available, message: String = "") {
        self.availability = availability
        self.message = message
    }

    /// The text to send, or `nil` when there is none.
    public var statusText: String? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(Self.maxMessageLength))
    }
}

/// The part of a vCard (XEP-0054, XEP-0292) Mintzo shows and edits. Empty strings stand for "not set".
public struct ContactCard: Sendable, Equatable {
    public var fullName: String
    public var nickname: String
    /// `yyyy-MM-dd`.
    public var birthday: String
    public var email: String
    public var phone: String
    public var organization: String
    public var title: String
    public var website: String
    public var note: String

    public init(
        fullName: String = "", nickname: String = "", birthday: String = "", email: String = "", phone: String = "",
        organization: String = "", title: String = "", website: String = "", note: String = ""
    ) {
        self.fullName = fullName
        self.nickname = nickname
        self.birthday = birthday
        self.email = email
        self.phone = phone
        self.organization = organization
        self.title = title
        self.website = website
        self.note = note
    }

    public var isEmpty: Bool { self == ContactCard() }

    /// Leading and trailing blanks removed from every field.
    public var trimmed: ContactCard {
        func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return ContactCard(
            fullName: trim(fullName), nickname: trim(nickname), birthday: trim(birthday), email: trim(email),
            phone: trim(phone), organization: trim(organization), title: trim(title), website: trim(website),
            note: trim(note))
    }

    /// Whether `text` is empty or a calendar date written `yyyy-MM-dd`.
    public static func isValidBirthday(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { return true }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return false }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day
    }

    /// A web address is only offered as a link when it is http or https.
    public var websiteURL: URL? {
        let text = website.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            url.host != nil
        else { return nil }
        return url
    }
}

/// Which messages the server keeps in the user's archive (XEP-0313 preferences).
public enum ArchivePolicy: String, CaseIterable, Sendable {
    case always
    case contacts
    case never

    /// The `default` attribute of `<prefs/>`.
    public var xmppValue: String {
        switch self {
        case .always: "always"
        case .contacts: "roster"
        case .never: "never"
        }
    }

    public init?(xmppValue: String) {
        switch xmppValue {
        case "always": self = .always
        case "roster": self = .contacts
        case "never": self = .never
        default: return nil
        }
    }
}

/// A moment in a contact's day, from their answer to an entity time request (XEP-0202).
public struct EntityTime: Sendable, Equatable {
    public var utc: Date
    /// Seconds east of UTC.
    public var offset: Int

    public init(utc: Date, offset: Int) {
        self.utc = utc
        self.offset = offset
    }

    /// Parses `<tzo/>` (`+01:00`, `-05:30`, `Z`).
    public static func offset(from text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value == "Z" { return 0 }
        guard value.count == 6, let sign = value.first, sign == "+" || sign == "-" else { return nil }
        let digits = value.dropFirst()
        let parts = digits.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2, let hours = Int(parts[0]),
            let minutes = Int(parts[1]), hours <= 14, minutes < 60
        else { return nil }
        let seconds = hours * 3600 + minutes * 60
        return sign == "-" ? -seconds : seconds
    }

    /// Writes an offset the way `<tzo/>` wants it.
    public static func offsetText(_ seconds: Int) -> String {
        let magnitude = abs(seconds)
        let hours = magnitude / 3600
        let minutes = (magnitude % 3600) / 60
        return (seconds < 0 ? "-" : "+") + twoDigits(hours) + ":" + twoDigits(minutes)
    }

    private static func twoDigits(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }

    /// The contact's local time of day at the moment `now`, written `HH:mm`.
    public func localTimeText(at now: Date = Date()) -> String {
        let shifted = now.addingTimeInterval(TimeInterval(offset))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = calendar.dateComponents([.hour, .minute], from: shifted)
        return Self.twoDigits(parts.hour ?? 0) + ":" + Self.twoDigits(parts.minute ?? 0)
    }
}
