import Foundation
import Network
import Security

/// Replays the stages of an XMPP connection one by one, each with a different networking API, so that a failed
/// sign-in shows which stage breaks: plain XMPP over Network.framework, the STARTTLS upgrade over CFStream
/// exactly as Martin does it, and Direct TLS over Network.framework. Results are lines for the connection log.
enum TLSLab {
    static func run(host: String, domain: String) async -> [String] {
        await withTaskGroup(of: (Int, String).self) { group in
            group.addTask {
                (0, "Lab XMPP \(host):5222 (Network.framework): \(await plainXMPP(host: host, port: 5222, domain: domain))")
            }
            group.addTask {
                (1, "Lab STARTTLS \(host):5222 (CFStream, as Martin does): \(await cfStreamStartTLS(host: host, port: 5222, domain: domain))")
            }
            group.addTask {
                (2, "Lab Direct TLS \(host):5223 (Network.framework): \(await directTLS(host: host, port: 5223, serverName: domain, trustAnyCertificate: false))")
            }
            group.addTask {
                (3, "Lab Direct TLS \(host):5223 (Network.framework, any certificate): \(await directTLS(host: host, port: 5223, serverName: domain, trustAnyCertificate: true))")
            }
            group.addTask {
                (4, "Lab HTTPS \(host):443 (Network.framework): \(await directTLS(host: host, port: 443, serverName: domain, trustAnyCertificate: false))")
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

    // MARK: STARTTLS through CFStream

    /// The same steps as Martin's socket connector: plain streams, features, `<starttls/>`, then the SSL settings
    /// set on the already open streams. Any stream error is reported with its domain and code.
    static func cfStreamStartTLS(host: String, port: Int, domain: String, timeout: TimeInterval = 8) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                let trial = StreamTrial(host: host, port: port, domain: domain) { continuation.resume(returning: $0) }
                trial.start(timeout: timeout)
            }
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

/// Runs on the main run loop like Martin's connector does.
private final class StreamTrial: NSObject, StreamDelegate, @unchecked Sendable {
    private enum Stage: String {
        case plain = "plain stream"
        case awaitingProceed = "waiting for <proceed/>"
        case secured = "TLS handshake"
    }

    private let host: String
    private let port: Int
    private let domain: String
    private let completion: (String) -> Void
    private let started = Date()
    private var input: InputStream?
    private var output: OutputStream?
    private var stage = Stage.plain
    private var buffer = ""
    private var features = ""
    private var trustNote: String?
    private var pending: [UInt8] = []
    private var finished = false

    init(host: String, port: Int, domain: String, completion: @escaping (String) -> Void) {
        self.host = host
        self.port = port
        self.domain = domain
        self.completion = completion
        super.init()
    }

    private var elapsed: String { String(format: "%.1f s", Date().timeIntervalSince(started)) }

    func start(timeout: TimeInterval) {
        var inStream: InputStream?
        var outStream: OutputStream?
        Stream.getStreamsToHost(withName: host, port: port, inputStream: &inStream, outputStream: &outStream)
        guard let inStream, let outStream else {
            finish("could not create the streams")
            return
        }
        input = inStream
        output = outStream
        for stream in [inStream, outStream] as [Stream] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .default)
        }
        enqueue(TLSLab.streamOpening(domain: domain))
        inStream.open()
        outStream.open()
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [self] in
            finish("no progress within \(Int(timeout)) s while in stage \"\(stage.rawValue)\" (\(TLSLab.snippet(buffer)))")
        }
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        guard !finished else { return }
        switch eventCode {
        case .errorOccurred:
            finish("stream error after \(elapsed) in stage \"\(stage.rawValue)\": \(Self.describe(aStream.streamError))")
        case .endEncountered:
            finish("server closed the connection after \(elapsed) in stage \"\(stage.rawValue)\" (\(TLSLab.snippet(buffer)))")
        case .hasSpaceAvailable:
            if stage == .secured { inspectTrust() }
            flush()
        case .hasBytesAvailable:
            if aStream === input { readAvailable() }
        default:
            break
        }
    }

    private func readAvailable() {
        guard let input else { return }
        var bytes = [UInt8](repeating: 0, count: 4096)
        while input.hasBytesAvailable {
            let count = input.read(&bytes, maxLength: bytes.count)
            if count <= 0 { break }
            buffer += String(decoding: bytes[0..<count], as: UTF8.self)
        }
        advance()
    }

    private func advance() {
        switch stage {
        case .plain:
            guard buffer.contains("</stream:features>") else { return }
            features = TLSLab.summarize(features: buffer)
            guard buffer.contains("<starttls") else {
                finish("no STARTTLS offered (\(features))")
                return
            }
            stage = .awaitingProceed
            buffer = ""
            enqueue(TLSLab.startTLSRequest)
        case .awaitingProceed:
            if buffer.contains("<proceed") {
                upgrade()
            } else if buffer.contains("<failure") {
                finish("server refused STARTTLS (\(TLSLab.snippet(buffer)))")
            }
        case .secured:
            inspectTrust()
            guard buffer.contains("</stream:features>") else { return }
            let note = trustNote ?? "peer trust unavailable"
            finish("TLS established after \(elapsed); \(note); features inside TLS: \(TLSLab.summarize(features: buffer))")
        }
    }

    /// The same calls as Martin's `configureTLS`, on streams that are already open.
    private func upgrade() {
        guard let input, let output else { return }
        let settings: NSDictionary = NSDictionary(
            objects: [StreamSocketSecurityLevel.negotiatedSSL, domain, kCFBooleanFalse as Any],
            forKeys: [kCFStreamSSLLevel as NSString, kCFStreamSSLPeerName as NSString, kCFStreamSSLValidatesCertificateChain as NSString])
        let key = CFStreamPropertyKey(rawValue: kCFStreamPropertySSLSettings)
        let readOK = CFReadStreamSetProperty(input as CFReadStream, key, settings as CFTypeRef)
        let writeOK = CFWriteStreamSetProperty(output as CFWriteStream, key, settings as CFTypeRef)
        if !readOK || !writeOK { finish("could not apply the SSL settings (input \(readOK), output \(writeOK))"); return }
        input.open()
        output.open()
        stage = .secured
        buffer = ""
        enqueue(TLSLab.streamOpening(domain: domain))
    }

    /// Checks the certificate the way Martin does (client policy) and the way it should be done (server policy).
    private func inspectTrust() {
        guard trustNote == nil,
              let value = input?.property(forKey: Stream.PropertyKey(rawValue: kCFStreamPropertySSLPeerTrust as String)),
              CFGetTypeID(value as AnyObject) == SecTrustGetTypeID()
        else { return }
        let trust = value as! SecTrust
        let chain = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
        guard let leaf = chain.first else { return }

        SecTrustSetPolicies(trust, SecPolicyCreateSSL(false, domain as CFString))
        let martinAccepts = SecTrustEvaluateWithError(trust, nil)
        let serverPolicyAccepts = ServerTrust.isTrusted(trust, domain: domain)
        let subject = SecCertificateCopySubjectSummary(leaf).map { $0 as String } ?? "unknown"
        trustNote = "certificate \(subject) (\(chain.count) in chain), server policy "
            + "\(serverPolicyAccepts ? "accepts" : "REJECTS"), Martin's client policy \(martinAccepts ? "accepts" : "REJECTS")"
    }

    /// Outgoing text waits here until the stream can take it: right after the TLS settings are applied it can't yet.
    private func enqueue(_ text: String) {
        pending += Array(text.utf8)
        flush()
    }

    private func flush() {
        guard let output, !pending.isEmpty, output.hasSpaceAvailable else { return }
        let written = output.write(pending, maxLength: pending.count)
        if written < 0 {
            finish("write failed in stage \"\(stage.rawValue)\": \(Self.describe(output.streamError))")
        } else {
            pending.removeFirst(written)
        }
    }

    private func finish(_ text: String) {
        guard !finished else { return }
        finished = true
        for stream in [input, output] as [Stream?] {
            stream?.delegate = nil
            stream?.close()
            stream?.remove(from: .main, forMode: .default)
        }
        completion(text)
    }

    private static func describe(_ error: Error?) -> String {
        guard let error else { return "no error information" }
        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code) (\(nsError.localizedDescription))"
    }
}
