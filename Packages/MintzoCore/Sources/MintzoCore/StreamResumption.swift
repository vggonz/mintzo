import Foundation

/// The XEP-0198 session of the account, as the app and the notification extension hand it to each other: whoever holds
/// the connection (never both at once) leaves the session on the server when it lets go, and the other resumes it.
///
/// `h` is the number of stanzas of the server that were handled, counted from the start of the session, and that were
/// acknowledged to it. The extension handles what the server queued for the phone while the app slept (it stores the
/// messages, and so acknowledges them), so the app resumes from the count the extension left, not from its own.
///
/// Whoever writes the record writes it before the acknowledgement it states goes out. If the process dies in between,
/// the record is never below what the server has counted as acknowledged (a resumption with a lower count is refused)
/// and never above what the server sent.
public struct StreamResumptionRecord: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable {
        /// The app holds the connection (or is about to): resuming it from elsewhere would cut the app off.
        case live
        /// The app let the connection go and the server holds the session.
        case suspended
        /// The notification extension holds the connection, or did until it was cut short. Only whoever holds the
        /// stream lock may rely on it.
        case extensionHeld = "extension"
    }

    public var phase: Phase
    /// The resumption identifier the server gave when it enabled stream management.
    public var id: String?
    /// The full address the server bound to the app's session. A stream that is resumed is not bound again, so the
    /// extension takes the address from here.
    public var boundJid: String?
    /// How many stanzas of the server were handled and acknowledged.
    public var h: UInt32
    /// How long the server said it holds a session that lost its connection, in seconds.
    public var maxSeconds: Int?
    public var updatedAt: Date
    /// How many times the extension has held the session. The app compares it with what it saw last: a change means
    /// the app's own count of the session is out of date.
    public var generation: Int
    /// The extension acknowledged stanzas whose effect only lives in the memory of the app (presence, roster and
    /// profile updates, room settings): the app has to sign in anew, and so learns them again, rather than resume.
    public var staleForApp: Bool

    public init(
        phase: Phase, id: String? = nil, boundJid: String? = nil, h: UInt32 = 0, maxSeconds: Int? = nil,
        updatedAt: Date = Date(), generation: Int = 0, staleForApp: Bool = false
    ) {
        self.phase = phase
        self.id = id
        self.boundJid = boundJid
        self.h = h
        self.maxSeconds = maxSeconds
        self.updatedAt = updatedAt
        self.generation = generation
        self.staleForApp = staleForApp
    }

    // A file written before the extension took part has neither of the last two.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        phase = try values.decode(Phase.self, forKey: .phase)
        id = try values.decodeIfPresent(String.self, forKey: .id)
        boundJid = try values.decodeIfPresent(String.self, forKey: .boundJid)
        h = try values.decode(UInt32.self, forKey: .h)
        maxSeconds = try values.decodeIfPresent(Int.self, forKey: .maxSeconds)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        generation = try values.decodeIfPresent(Int.self, forKey: .generation) ?? 0
        staleForApp = try values.decodeIfPresent(Bool.self, forKey: .staleForApp) ?? false
    }

    /// Whether the extension may try to resume: the app let go of the session, or an earlier run of the extension did
    /// (an `.extensionHeld` record is only to be trusted by whoever holds the stream lock, which says that run is over).
    /// Whether the server still has the session is for the server to say.
    public var isResumable: Bool {
        phase != .live && id?.isEmpty == false && boundJid?.isEmpty == false
    }
}

/// What the app does with the session before it connects again, after it left the session to the extension.
public enum StreamTakeover: Equatable, Sendable {
    /// The extension did not use the session: the app's own count of it is right.
    case keepOwn
    /// The extension used it, so what it acknowledged is more than the app's count says: resume from its record.
    case adopt(StreamResumptionRecord)
    /// There is nothing to resume, or the extension took in what only the app can learn again: sign in anew.
    case signInAnew

    /// - Parameters:
    ///   - found: the record in the file, read while holding the stream lock.
    ///   - leftGeneration: the generation of the record the app wrote when it let go of the session. The extension gives
    ///     every record it writes the next one, so any other value means it used the session (or that the file was
    ///     replaced), and the app cannot tell what it did to the count.
    public static func decide(found: StreamResumptionRecord?, leftGeneration: Int) -> StreamTakeover {
        guard let found else { return .signInAnew }
        if found.phase == .suspended, found.generation == leftGeneration { return .keepOwn }
        if found.isResumable, !found.staleForApp { return .adopt(found) }
        return .signInAnew
    }
}

/// The record in a file of the shared container. Every failure reads as "no record": the extension then goes the long
/// way round, which is always right.
public struct StreamResumptionStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> StreamResumptionRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(StreamResumptionRecord.self, from: data)
    }

    public func save(_ record: StreamResumptionRecord) {
        guard let data = try? Self.encoder.encode(record) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: url)
    }

    /// Removes the record only if it is still the one that was read: the app may have written a newer one meanwhile.
    /// What is compared is what the file would hold for it: a time kept as seconds since 1970 does not always come back
    /// as the same `Date`, which would leave a record that is of no use in place.
    public func clear(ifMatching record: StreamResumptionRecord) {
        guard let current = load(), let data = try? Self.encoder.encode(record),
            let expected = try? Self.decoder.decode(StreamResumptionRecord.self, from: data), current == expected
        else { return }
        clear()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
