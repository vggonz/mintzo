import Foundation
import Network
import Security

/// Probes a server through the system networking stack (Network.framework) independently of the XMPP library,
/// so that a failed sign-in can be told apart from a server or network problem: plain XMPP up to the STARTTLS
/// offer and Direct TLS with the negotiated protocol, cipher and certificate. Results are lines for the
/// connection log.
enum TLSLab {
    static func run(host: String, domain: String) async -> [String] {
        await withTaskGroup(of: (Int, String).self) { group in
            group.addTask {
                (0, "Lab XMPP \(host):5222 (Network.framework): \(await plainXMPP(host: host, port: 5222, domain: domain))")
            }
            group.addTask {
                (1, "Lab Direct TLS \(host):5223 (Network.framework): \(await directTLS(host: host, port: 5223, serverName: domain, trustAnyCertificate: false))")
            }
            group.addTask {
                (2, "Lab Direct TLS \(host):5223 (Network.framework, any certificate): \(await directTLS(host: host, port: 5223, serverName: domain, trustAnyCertificate: true))")
            }
            group.addTask {
                (3, "Lab HTTPS \(host):443 (Network.framework): \(await directTLS(host: host, port: 443, serverName: domain, trustAnyCertificate: false))")
            }
            var collected: [(Int, String)] = []
            for await line in group { collected.append(line) }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    // MARK: Plain XMPP

    /// Opens a stream without TLS, reads the features and, when STARTTLS is offered, asks for it.
    static func plainXMPP(host: String, port: Int, domain: String, timeout: TimeInterval = 5) async -> String {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return "invalid port" }
        return await withCheckedContinuation { continuation in
            let probe = PlainProbe(host: host, port: nwPort, domain: domain) { continuation.resume(returning: $0) }
            probe.start(timeout: timeout)
        }
    }

    // MARK: Direct TLS

    /// Opens a TLS connection from the first byte and reports the negotiated protocol, cipher and certificate.
    static func directTLS(
        host: String, port: Int, serverName: String, trustAnyCertificate: Bool, timeout: TimeInterval = 6
    ) async -> String {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return "invalid port" }
        return await withCheckedContinuation { continuation in
            let gate = OnceGate()
            let started = Date()
            let queue = DispatchQueue(label: "mintza.lab.tls")

            let tlsOptions = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, serverName)
            if trustAnyCertificate {
                sec_protocol_options_set_verify_block(tlsOptions.securityProtocolOptions, { _, _, complete in complete(true) }, queue)
            }
            let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: NWParameters(tls: tlsOptions))

            let finish: @Sendable (String) -> Void = { text in
                guard gate.claim() else { return }
                connection.cancel()
                continuation.resume(returning: text)
            }
            let elapsed: @Sendable () -> String = { String(format: "%.1f s", Date().timeIntervalSince(started)) }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish("established in \(elapsed()): \(negotiated(on: connection))")
                case .waiting(let error), .failed(let error):
                    finish("failed after \(elapsed()): \(NetworkProbe.describe(error))")
                default:
                    break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) { finish("no answer within \(Int(timeout)) s") }
            connection.start(queue: queue)
        }
    }

    private static func negotiated(on connection: NWConnection) -> String {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return "no TLS metadata"
        }
        let security = metadata.securityProtocolMetadata
        let version = sec_protocol_metadata_get_negotiated_tls_protocol_version(security).rawValue
        let suite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(security).rawValue

        var subject = "unknown"
        var isLeaf = true
        _ = sec_protocol_metadata_access_peer_certificate_chain(security) { certificate in
            guard isLeaf else { return }
            isLeaf = false
            let reference = sec_certificate_copy_ref(certificate).takeRetainedValue()
            if let summary = SecCertificateCopySubjectSummary(reference) { subject = summary as String }
        }
        let protocolName: String
        switch version {
        case 0x0303: protocolName = "TLS 1.2"
        case 0x0304: protocolName = "TLS 1.3"
        default: protocolName = String(format: "protocol 0x%04x", UInt32(version))
        }
        return "\(protocolName), cipher 0x\(String(suite, radix: 16)), certificate \(subject)"
    }

    // MARK: Shared parsing

    static func streamOpening(domain: String) -> String {
        "<?xml version='1.0'?><stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' version='1.0' to='\(domain)'>"
    }

    static let startTLSRequest = "<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>"

    /// What a `<stream:features>` element offers, in one line.
    static func summarize(features text: String) -> String {
        var parts: [String] = []
        if text.contains("<starttls") {
            let required = text.range(of: "<starttls[^>]*>\\s*<required", options: .regularExpression) != nil
            parts.append(required ? "STARTTLS required" : "STARTTLS offered")
        } else {
            parts.append("no STARTTLS")
        }
        let mechanisms = captures("<mechanism>([^<]+)</mechanism>", in: text)
        if !mechanisms.isEmpty { parts.append("SASL " + mechanisms.joined(separator: " ")) }
        return parts.joined(separator: ", ")
    }

    static func snippet(_ text: String) -> String {
        text.isEmpty ? "nothing received" : "received: " + String(text.prefix(160)).replacingOccurrences(of: "\n", with: " ")
    }

    private static func captures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }
}

/// Plain TCP, then the XMPP stream header, the features and the `<starttls/>` request.
private final class PlainProbe: @unchecked Sendable {
    private let connection: NWConnection
    private let domain: String
    private let queue = DispatchQueue(label: "mintza.lab.plain")
    private let started = Date()
    private let gate = OnceGate()
    private let completion: (String) -> Void
    private var buffer = ""
    private var features = ""
    private var awaitingProceed = false

    init(host: String, port: NWEndpoint.Port, domain: String, completion: @escaping (String) -> Void) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        self.domain = domain
        self.completion = completion
    }

    private var elapsed: String { String(format: "%.1f s", Date().timeIntervalSince(started)) }

    func start(timeout: TimeInterval) {
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                send(TLSLab.streamOpening(domain: domain))
                receive()
            case .waiting(let error), .failed(let error):
                finish("TCP failed after \(elapsed): \(NetworkProbe.describe(error))")
            default:
                break
            }
        }
        queue.asyncAfter(deadline: .now() + timeout) { [self] in
            finish("no answer within \(Int(timeout)) s (\(TLSLab.snippet(buffer)))")
        }
        connection.start(queue: queue)
    }

    private func send(_ text: String) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [self] data, _, isComplete, error in
            if let data { buffer += String(decoding: data, as: UTF8.self) }
            if let error {
                finish("read failed after \(elapsed): \(NetworkProbe.describe(error))")
            } else if process() {
                return
            } else if isComplete {
                finish("server closed the connection after \(elapsed) (\(TLSLab.snippet(buffer)))")
            } else {
                receive()
            }
        }
    }

    /// Returns whether the exchange is over.
    private func process() -> Bool {
        if buffer.contains("<stream:error") {
            finish("stream error after \(elapsed) (\(TLSLab.snippet(buffer)))")
            return true
        }
        if !awaitingProceed {
            guard buffer.contains("</stream:features>") else { return false }
            features = TLSLab.summarize(features: buffer)
            guard buffer.contains("<starttls") else {
                finish("features after \(elapsed): \(features)")
                return true
            }
            awaitingProceed = true
            buffer = ""
            send(TLSLab.startTLSRequest)
            return false
        }
        if buffer.contains("<proceed") {
            finish("\(features); server answered <proceed/> after \(elapsed)")
            return true
        }
        if buffer.contains("<failure") {
            finish("\(features); server refused STARTTLS (\(TLSLab.snippet(buffer)))")
            return true
        }
        return false
    }

    private func finish(_ text: String) {
        guard gate.claim() else { return }
        connection.cancel()
        completion(text)
    }
}
