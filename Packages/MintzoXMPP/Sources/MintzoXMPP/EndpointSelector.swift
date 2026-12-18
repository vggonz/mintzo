import Foundation
import Martin
import MintzoCore

/// Chooses the server address Martin connects to.
///
/// Martin connects to the first SRV record only (Direct TLS records first) and never falls back, so a closed
/// or broken port made every attempt fail. This resolver serves a single candidate per attempt; the session
/// reports failures and the next attempt gets the next candidate (see `EndpointPlanner`).
final class EndpointSelector: DNSSrvResolver, @unchecked Sendable {
    private let resolver = XMPPDNSSrvResolver(directTlsEnabled: true)
    private let lock = NSLock()
    private var candidates: [EndpointCandidate] = []
    private var failed = Set<String>()
    private var current: EndpointCandidate?
    private var lookupGeneration = 0
    private var preferred: EndpointCandidate?
    private var eventHandler: (@Sendable (String) -> Void)?

    var onEvent: (@Sendable (String) -> Void)? {
        get { lock.withLock { eventHandler } }
        set { lock.withLock { eventHandler = newValue } }
    }

    /// Every address known from the last lookup, in the order they are tried.
    var knownCandidates: [EndpointCandidate] { lock.withLock { candidates } }

    /// Records that the address served last could not be used. Returns whether another one is left to try;
    /// when none is left the round is over and the next attempt starts again from the first address.
    func markCurrentFailed() -> Bool {
        lock.withLock {
            // The lookup itself didn't finish, so no address was tried: let the caller back off instead.
            guard let current else {
                failed.removeAll()
                return false
            }
            failed.insert(current.key)
            if current == preferred { preferred = nil }
            if EndpointPlanner.next(in: candidates, excluding: failed) != nil { return true }
            failed.removeAll()
            return false
        }
    }

    /// The address that just worked is tried first from now on, so reconnections skip the ones that failed.
    func markWorking() {
        lock.withLock {
            preferred = current
            failed.removeAll()
        }
    }

    func resolve(domain: String, for jid: BareJID, completionHandler: @escaping (Result<XMPPSrvResult, DNSError>) -> Void) {
        let generation: Int = lock.withLock {
            current = nil
            lookupGeneration += 1
            return lookupGeneration
        }
        resolver.resolve(domain: domain, for: jid) { [self] result in
            var records: [SRVRecordInfo] = []
            let summary: String
            switch result {
            case .success(let srv):
                records = Self.records(from: srv)
                summary = records.isEmpty
                    ? "No SRV records for \(domain)"
                    : "SRV records: " + records.map { "\($0.directTLS ? "tls" : "starttls") \($0.host):\($0.port)" }.joined(separator: ", ")
            case .failure:
                summary = "SRV lookup failed for \(domain)"
            }

            let list = EndpointPlanner.candidates(domain: domain, records: records)
            let (choice, handler): (EndpointCandidate, (@Sendable (String) -> Void)?) = lock.withLock {
                candidates = list
                let next: EndpointCandidate
                if let preferred, list.contains(preferred), !failed.contains(preferred.key) {
                    next = preferred
                } else {
                    next = EndpointPlanner.next(in: list, excluding: failed) ?? list[0]
                }
                // A lookup that outlived its attempt must not claim an address nobody tried.
                if generation == lookupGeneration { current = next }
                return (next, eventHandler)
            }
            handler?(summary)
            handler?("Trying \(choice.label)")

            let record = XMPPSrvRecord(port: choice.port, weight: 0, priority: 0, target: choice.host, directTls: choice.directTLS)
            completionHandler(.success(XMPPSrvResult(domain: domain, records: [record])))
        }
    }

    func markAsInvalid(for domain: String, record: XMPPSrvRecord, for: TimeInterval) {}

    func markAsInvalid(for domain: String, host: String, port: Int, for: TimeInterval) {}

    // Martin keeps the record fields internal, but the records are Codable.
    private struct RecordDTO: Decodable {
        let port: Int
        let weight: Int
        let priority: Int
        let target: String
        let directTls: Bool
    }

    private struct ResultDTO: Decodable {
        let records: [RecordDTO]
    }

    private static func records(from result: XMPPSrvResult) -> [SRVRecordInfo] {
        guard let data = try? JSONEncoder().encode(result), let decoded = try? JSONDecoder().decode(ResultDTO.self, from: data)
        else { return [] }
        return decoded.records.map {
            SRVRecordInfo(host: $0.target, port: $0.port, priority: $0.priority, weight: $0.weight, directTLS: $0.directTls)
        }
    }
}
