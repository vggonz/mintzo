import Foundation

/// Why a connection attempt or an established session ended.
public enum ConnectionFailure: Sendable, Equatable {
    case authenticationFailed
    case serverNotFound
    case timeout
    case certificateRejected
    case connectionLost
    case streamError(String)
    case other(String)

    /// Retrying cannot fix these without the user changing something.
    public var isPermanent: Bool {
        switch self {
        case .authenticationFailed, .certificateRejected: return true
        case .serverNotFound, .timeout, .connectionLost, .streamError, .other: return false
        }
    }

    /// The socket or TLS layer failed before an XMPP session existed, so another server address may work.
    public var isTransportFailure: Bool {
        switch self {
        case .serverNotFound, .timeout, .connectionLost: return true
        case .authenticationFailed, .certificateRejected, .streamError, .other: return false
        }
    }
}

/// Connection state as presented to the user.
public enum ConnectionStatus: Sendable, Equatable {
    case offline
    case connecting
    case connected
    case waitingToRetry(attempt: Int, delay: TimeInterval)
    case failed(ConnectionFailure)

    public var isConnected: Bool { self == .connected }

    /// True while the app is trying (or about to try) to reach the server.
    public var isWorking: Bool {
        switch self {
        case .connecting, .waitingToRetry: return true
        case .offline, .connected, .failed: return false
        }
    }
}

/// Exponential backoff with jitter for automatic reconnection.
public struct ReconnectPolicy: Sendable, Equatable {
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    /// Fraction of the delay that is randomly added or removed (0.2 = ±20 %).
    public var jitter: Double

    public init(baseDelay: TimeInterval = 1, maxDelay: TimeInterval = 60, jitter: Double = 0.2) {
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.jitter = jitter
    }

    /// Delay before the given attempt (1 = first retry). `randomUnit` is in 0...1 and is injectable for tests.
    public func delay(forAttempt attempt: Int, randomUnit: Double = Double.random(in: 0...1)) -> TimeInterval {
        let exponent = Double(max(attempt, 1) - 1)
        let raw = min(baseDelay * pow(2, min(exponent, 30)), maxDelay)
        let spread = (randomUnit * 2 - 1) * jitter
        return min(max(raw * (1 + spread), 0), maxDelay)
    }

    public func shouldRetry(after failure: ConnectionFailure) -> Bool { !failure.isPermanent }
}

/// Features advertised by the server (XEP-0030), with the ones Mintzo cares about decoded.
public struct ServerCapabilities: Sendable, Equatable {
    public let features: Set<String>

    public init(features: some Sequence<String>) {
        self.features = Set(features)
    }

    public static let empty = ServerCapabilities(features: [String]())

    public var supportsMAM: Bool { features.contains("urn:xmpp:mam:2") }
    public var supportsCarbons: Bool { features.contains("urn:xmpp:carbons:2") }
    public var supportsClientStateIndication: Bool { features.contains("urn:xmpp:csi:0") }
    public var supportsStreamManagement: Bool { features.contains("urn:xmpp:sm:3") }
    public var supportsPush: Bool { features.contains("urn:xmpp:push:0") }
    /// The server can leave out the pushes of senders it is told about (Tigase's `muted` filter).
    public var supportsMutedPushFilter: Bool { features.contains("tigase:push:filter:muted:0") }
    public var supportsBlocking: Bool { features.contains("urn:xmpp:blocking") }
    /// In-band registration (XEP-0077): changing the password and deleting the account.
    public var supportsRegistration: Bool { features.contains("jabber:iq:register") }
    public var supportsVCard: Bool { !features.isDisjoint(with: ["vcard-temp", "urn:ietf:params:xml:ns:vcard-4.0"]) }
    /// XEP-0402 servers advertise the `#compat` variants rather than the bare namespace.
    public var supportsBookmarks: Bool {
        !features.isDisjoint(with: ["urn:xmpp:bookmarks:1", "urn:xmpp:bookmarks:1#compat", "urn:xmpp:bookmarks:1#compat-pep"])
    }

    /// Rows for the "Server features" screen: stable order, one entry per feature of interest.
    public var summary: [Entry] {
        [
            Entry(xep: "XEP-0198", title: "Stream management", isAvailable: supportsStreamManagement),
            Entry(xep: "XEP-0280", title: "Message carbons", isAvailable: supportsCarbons),
            Entry(xep: "XEP-0313", title: "Message archive (MAM)", isAvailable: supportsMAM),
            Entry(xep: "XEP-0352", title: "Client state indication", isAvailable: supportsClientStateIndication),
            Entry(xep: "XEP-0357", title: "Push notifications", isAvailable: supportsPush),
            Entry(xep: "XEP-0191", title: "Blocking", isAvailable: supportsBlocking),
            Entry(xep: "XEP-0402", title: "Bookmarks", isAvailable: supportsBookmarks),
            Entry(xep: "XEP-0077", title: "Account management", isAvailable: supportsRegistration),
            Entry(xep: "XEP-0054", title: "Profiles (vCard)", isAvailable: supportsVCard),
        ]
    }

    public struct Entry: Sendable, Equatable, Identifiable {
        public let xep: String
        public let title: String
        public let isAvailable: Bool
        public var id: String { xep }
    }
}

/// What the user typed in the sign-in form.
public enum LoginAddressError: Error, Sendable, Equatable {
    case empty
    case missingUser
    case invalid
}

public enum LoginAddress {
    /// Parses "user@server" (an `xmpp:` prefix and a resource are tolerated and dropped).
    public static func parse(_ input: String) throws -> JID {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("xmpp:") { text.removeFirst(5) }
        guard !text.isEmpty else { throw LoginAddressError.empty }
        guard let jid = JID(text) else { throw LoginAddressError.invalid }
        guard let local = jid.local else { throw LoginAddressError.missingUser }
        let spaces = CharacterSet.whitespacesAndNewlines
        guard !jid.domain.hasPrefix("."), !jid.domain.hasSuffix("."),
            jid.domain.rangeOfCharacter(from: spaces) == nil, local.rangeOfCharacter(from: spaces) == nil
        else {
            throw LoginAddressError.invalid
        }
        return jid.bare
    }
}
