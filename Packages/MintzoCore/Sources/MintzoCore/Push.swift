import Foundation

/// The APNs device token as the app server wants it: lowercase hex, used as the node of the push registration.
public enum PushToken {
    /// Push app servers commonly ignore tokens shorter than 64 or longer than 512 characters.
    public static let hexLengths = 64...512

    public static func hex(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    public static func isValid(_ hex: String) -> Bool {
        hexLengths.contains(hex.count) && hex.count.isMultiple(of: 2) && hex.allSatisfy(\.isHexDigit)
    }
}

/// What a server is told in order to push to this device (XEP-0357): the app server's address and the device token.
public struct PushRegistration: Sendable, Equatable {
    /// The app server, a component such as `push.chat.example.org`.
    public let serviceJid: String
    public let token: String

    /// `nil` when the service is not a plain domain or the token is not a usable APNs token.
    public init?(serviceJid: String, token: String) {
        guard let service = JID(serviceJid), service.local == nil, service.isBare else { return nil }
        let token = token.lowercased()
        guard PushToken.isValid(token) else { return nil }
        self.serviceJid = service.domain
        self.token = token
    }

    /// A single line that `init?(storageValue:)` reads back, for remembering what the server holds across launches.
    public var storageValue: String { "\(serviceJid) \(token)" }

    public init?(storageValue: String) {
        let parts = storageValue.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        self.init(serviceJid: String(parts[0]), token: String(parts[1]))
    }
}

/// What the user sees about push on this account.
public enum PushStatus: Sendable, Equatable {
    /// Nothing is registered: the switch is off, or this device has no push token.
    case off
    /// Waiting for the connection, or for the server to say what it supports.
    case waiting
    /// The server does not offer push notifications (XEP-0357).
    case unsupported
    /// The server will tell the app server about new messages while the app is not connected.
    case active
    /// The server refused the registration; the text is its answer.
    case failed(String)
}

/// Decides what the session has to tell the server so that its push registration matches what is wanted.
public enum PushSync {
    public enum Action: Sendable, Equatable {
        case none
        /// Registers `registration`; `replacing` is the previous one, removed first so the server stops using it.
        case enable(PushRegistration, replacing: PushRegistration?)
        case disable(PushRegistration)
    }

    /// - Parameters:
    ///   - wanted: what the app wants registered (`nil` when push is off or there is no token).
    ///   - registered: what the server confirmed during this stream.
    ///   - known: what the server is believed to hold from earlier streams or launches (it keeps registrations until
    ///     told otherwise). It is removed when it differs from `wanted`, and when `wanted` is `nil`.
    ///   - serverKnown: the server's features have arrived, so `serverSupportsPush` can be trusted.
    ///   - refused: the server refused this registration already; it is not repeated until something changes.
    ///   - mutedWanted: the conversations the server should not push for (see `PushFilter`).
    ///   - mutedRegistered: what the confirmed registration holds of them.
    ///   - serverFiltersMuted: the server can filter by sender; without it the two lists are of no concern.
    ///     Registering again with the same service and token replaces the filter, so no removal comes first.
    public static func next(
        wanted: PushRegistration?, registered: PushRegistration?, known: PushRegistration? = nil, connected: Bool,
        serverKnown: Bool, serverSupportsPush: Bool, refused: Bool = false,
        mutedWanted: [String] = [], mutedRegistered: [String] = [], serverFiltersMuted: Bool = false
    ) -> Action {
        guard connected else { return .none }
        let held = known ?? registered
        guard let wanted else {
            return held.map(Action.disable) ?? .none
        }
        guard serverKnown, serverSupportsPush, !refused else { return .none }
        if wanted == registered {
            return serverFiltersMuted && mutedWanted != mutedRegistered ? .enable(wanted, replacing: nil) : .none
        }
        return .enable(wanted, replacing: held == wanted ? nil : held)
    }

    public static func status(
        wanted: PushRegistration?, registered: PushRegistration?, connected: Bool,
        serverKnown: Bool, serverSupportsPush: Bool, failure: String?
    ) -> PushStatus {
        guard wanted != nil else { return .off }
        if let failure { return .failed(failure) }
        if wanted == registered { return .active }
        guard connected, serverKnown else { return .waiting }
        return serverSupportsPush ? .waiting : .unsupported
    }
}

/// The conversations the server is asked not to push for, so that no message of theirs wakes this device at all.
/// A server that filters by sender (Tigase's `muted` filter, offered by Prosody's `cloud_notify_filters`) remembers
/// the list until the next registration, and a mute that ends by itself cannot take it back while the app is closed.
/// So only mutes without an end count, and only for groups: a chat with one person also carries their calls, which
/// ring whatever the mute says. Everything else is judged by the notification extension from what it finds.
public enum PushFilter {
    public static func mutedJids(in conversations: [Conversation], at date: Date = Date()) -> [String] {
        let jids = conversations
            .filter { $0.kind == .groupchat && $0.isMutedForever(at: date) }
            .compactMap { JID($0.jid) }
            .filter { $0.local != nil && $0.isBare }
            .map(\.bareString)
        return Array(Set(jids)).sorted()
    }
}
