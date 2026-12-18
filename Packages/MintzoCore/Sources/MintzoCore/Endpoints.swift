import Foundation

/// One SRV record (RFC 2782) of an XMPP service, independent of the XMPP library.
public struct SRVRecordInfo: Sendable, Equatable {
    public let host: String
    public let port: Int
    public let priority: Int
    public let weight: Int
    public let directTLS: Bool

    public init(host: String, port: Int, priority: Int, weight: Int, directTLS: Bool) {
        self.host = host
        self.port = port
        self.priority = priority
        self.weight = weight
        self.directTLS = directTLS
    }
}

/// A server address to try: STARTTLS (XEP-0368 `_xmpp-client`) or Direct TLS (`_xmpps-client`).
public struct EndpointCandidate: Sendable, Hashable {
    public let host: String
    public let port: Int
    public let directTLS: Bool

    public init(host: String, port: Int, directTLS: Bool) {
        self.host = host
        self.port = port
        self.directTLS = directTLS
    }

    public var key: String { "\(directTLS ? "tls" : "starttls")://\(host):\(port)" }

    public var label: String { "\(directTLS ? "Direct TLS" : "STARTTLS") \(host):\(port)" }
}

public enum EndpointPlanner {
    public static let defaultPort = 5222
    public static let defaultDirectTLSPort = 5223

    /// Ordered list of addresses to try: STARTTLS records first (priority ascending, weight descending), then
    /// Direct TLS records, then the bare domain on the default STARTTLS port and on the default Direct TLS port.
    /// Duplicates are dropped.
    ///
    /// The XMPP library only tries the first record it is given, so the caller walks this list itself.
    public static func candidates(domain: String, records: [SRVRecordInfo]) -> [EndpointCandidate] {
        func ordered(_ directTLS: Bool) -> [EndpointCandidate] {
            records
                .filter { $0.directTLS == directTLS && !$0.host.isEmpty }
                .sorted { ($0.priority, -$0.weight) < ($1.priority, -$1.weight) }
                .map { EndpointCandidate(host: $0.host, port: $0.port, directTLS: directTLS) }
        }
        let fallback = [
            EndpointCandidate(host: domain, port: defaultPort, directTLS: false),
            EndpointCandidate(host: domain, port: defaultDirectTLSPort, directTLS: true),
        ]
        let all = ordered(false) + ordered(true) + fallback
        var seen = Set<EndpointCandidate>()
        return all.filter { seen.insert($0).inserted }
    }

    /// The first candidate that hasn't failed yet.
    public static func next(in candidates: [EndpointCandidate], excluding failed: Set<String>) -> EndpointCandidate? {
        candidates.first { !failed.contains($0.key) }
    }
}
