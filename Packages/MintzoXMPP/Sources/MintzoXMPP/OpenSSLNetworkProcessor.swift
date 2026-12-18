import Foundation
import Martin
import MintzoTLS
import Security

private enum ProcessorError: Error {
    case closed
    case failed(String)
}

/// Runs the TLS session of a Martin connection on OpenSSL.
///
/// Martin's default connector uses CFStream, which sits on SecureTransport: it stops at TLS 1.2, and a server
/// that requires TLS 1.3 (Snikket's default) makes it fail with `errSSLPeerProtocolVersion` (-9836), reported as
/// a plain timeout. This processor sits in the network stack of `SocketConnectorNetwork`, which gives it the
/// bytes before and after the encryption for both Direct TLS and a STARTTLS upgrade.
///
/// OpenSSL does not check the certificate; `certificateValidation` does, with the system trust store.
final class OpenSSLNetworkProcessor: ConnectorBase.NetworkProcessor, SSLNetworkProcessor {
    private enum State {
        case idle
        case handshaking
        case active
        case closed
    }

    private let log: @Sendable (String) -> Void
    // Everything runs on the connector's queue; the lock only guards against a stray caller.
    private let lock = NSRecursiveLock()
    private var engine: TLSEngine?
    private var state = State.idle
    private var pending: [(data: Data, completion: WriteCompletion)] = []
    private var alpnProtocols: [String] = []

    var serverName: String?
    var certificateValidation: SSLCertificateValidation = .default
    var certificateValidationFailed: ((SecTrust?) -> Void)?

    init(log: @escaping @Sendable (String) -> Void) {
        self.log = log
        super.init()
    }

    func setALPNProtocols(_ protocols: [String]) {
        lock.withLock { alpnProtocols = protocols }
    }

    override func read(data: Data) {
        lock.withLock {
            guard state == .handshaking || state == .active, let engine else { return }
            process(engine.receive(data))
        }
    }

    override func write(data: Data, completion: WriteCompletion) {
        lock.withLock {
            switch state {
            case .closed:
                completion.completed(result: .failure(ProcessorError.closed))
            case .idle:
                pending.append((data, completion))
                startHandshake()
            case .handshaking:
                pending.append((data, completion))
            case .active:
                if let engine { encrypt(data, completion: completion, with: engine) }
            }
        }
    }

    // MARK: Handshake

    private func startHandshake() {
        guard let serverName else {
            fail("no server name to connect to")
            return
        }
        do {
            let engine = try TLSEngine(serverName: serverName, alpnProtocols: alpnProtocols)
            self.engine = engine
            state = .handshaking
            process(engine.startHandshake())
        } catch {
            fail("\(error)")
        }
    }

    private func process(_ output: TLSOutput) {
        if !output.network.isEmpty { super.write(data: output.network, completion: .none) }
        if let error = output.error {
            fail(error.message)
            return
        }
        if output.handshakeCompleted {
            guard verifyPeer() else { return }
            state = .active
            flushPending()
        }
        if !output.application.isEmpty, state == .active { super.read(data: output.application) }
        // Martin's read loop ignores a remote FIN, so the session has to be told the channel is gone.
        if output.closedByPeer { fail("the server closed the TLS connection") }
    }

    /// The peer has to prove it is the server of the account's domain before a single byte goes out.
    private func verifyPeer() -> Bool {
        guard let engine else { return false }
        if let info = engine.sessionInfo {
            log("TLS \(info.version), \(info.cipher), ALPN \(info.alpnProtocol ?? "none")")
        }
        let certificates = engine.peerCertificates().compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        var created: SecTrust?
        guard !certificates.isEmpty,
              SecTrustCreateWithCertificates(certificates as CFArray, SecPolicyCreateBasicX509(), &created) == errSecSuccess,
              let trust = created
        else {
            fail("the server sent no usable certificate")
            return false
        }

        let domain = serverName ?? ""
        let accepted: Bool
        switch certificateValidation {
        case .default:
            accepted = ServerTrust.isTrusted(trust, domain: domain)
        case .fingerprint(let fingerprint):
            accepted = SslCertificateValidator.validateSslCertificate(domain: domain, fingerprint: fingerprint, trust: trust)
        case .customValidator(let validator):
            accepted = validator(trust)
        }
        if !accepted { fail("the server certificate was rejected", trust: trust) }
        return accepted
    }

    // MARK: Data

    private func flushPending() {
        let queued = pending
        pending.removeAll()
        for entry in queued {
            guard state == .active, let engine else {
                entry.completion.completed(result: .failure(ProcessorError.closed))
                continue
            }
            encrypt(entry.data, completion: entry.completion, with: engine)
        }
    }

    private func encrypt(_ data: Data, completion: WriteCompletion, with engine: TLSEngine) {
        guard !data.isEmpty else {
            completion.completed(result: .success(()))
            return
        }
        let output = engine.encrypt(data)
        if let error = output.error {
            completion.completed(result: .failure(ProcessorError.failed(error.message)))
            fail(error.message)
            return
        }
        super.write(data: output.network, completion: completion)
    }

    private func fail(_ message: String, trust: SecTrust? = nil) {
        guard state != .closed else { return }
        state = .closed
        log("TLS failed: \(message)")
        let queued = pending
        pending.removeAll()
        for entry in queued { entry.completion.completed(result: .failure(ProcessorError.failed(message))) }
        // Martin tears the connection down from here; a certificate gives `.sslCertError`, nil a closed connection.
        certificateValidationFailed?(trust)
    }
}

struct OpenSSLProcessorProvider: NetworkProcessorProvider {
    let providedFeatures: [ConnectorFeature] = [.TLS]
    let log: @Sendable (String) -> Void

    func supply() -> SocketConnector.NetworkProcessor {
        OpenSSLNetworkProcessor(log: log)
    }
}
