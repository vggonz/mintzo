import Foundation
import OpenSSL

/// Lowest protocol version the engine accepts.
public enum TLSMinimumVersion: Sendable {
    case tls12
    case tls13

    fileprivate var openSSLValue: Int {
        switch self {
        case .tls12: return Int(TLS1_2_VERSION)
        case .tls13: return Int(TLS1_3_VERSION)
        }
    }
}

public struct TLSError: Error, Equatable, CustomStringConvertible, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// What a call to the engine produced; the caller moves each part to where it belongs.
public struct TLSOutput {
    /// Encrypted bytes that must be written to the socket, in order.
    public internal(set) var network = Data()
    /// Decrypted bytes for the application protocol.
    public internal(set) var application = Data()
    /// Set once, by the call that finished the handshake. The peer certificate has not been
    /// verified at that point: the caller has to check it before it trusts `application` or sends data.
    public internal(set) var handshakeCompleted = false
    /// The peer sent close_notify.
    public internal(set) var closedByPeer = false
    /// The session is unusable. `network` may still hold an alert that should be sent.
    public internal(set) var error: TLSError?

    public init() {}
}

public struct TLSSessionInfo: Equatable, Sendable {
    /// For example "TLSv1.3".
    public let version: String
    public let cipher: String
    /// The application protocol the server selected (ALPN), if any.
    public let alpnProtocol: String?
}

/// A TLS 1.2/1.3 client on OpenSSL with memory buffers instead of a socket ("sans-IO"): the caller
/// feeds it the bytes it reads and sends the bytes it returns, which lets the same engine upgrade an
/// existing XMPP stream (STARTTLS) or protect a fresh connection (Direct TLS).
///
/// OpenSSL does not check the certificate here; the caller gets the chain and decides.
/// Not thread-safe: use it from one queue or behind a lock.
public final class TLSEngine {
    private let ssl: OpaquePointer
    private let readBuffer: OpaquePointer
    private let writeBuffer: OpaquePointer
    private var established = false
    private var finished = false

    public private(set) var sessionInfo: TLSSessionInfo?

    public init(serverName: String, alpnProtocols: [String] = [], minimumVersion: TLSMinimumVersion = .tls12) throws {
        guard let context = SSL_CTX_new(TLS_client_method()) else {
            throw TLSError("Could not create the TLS context")
        }
        // The session keeps its own reference to the context.
        defer { SSL_CTX_free(context) }
        _ = SSL_CTX_ctrl(context, SSL_CTRL_SET_MIN_PROTO_VERSION, minimumVersion.openSSLValue, nil)

        guard let ssl = SSL_new(context), let readBuffer = BIO_new(BIO_s_mem()), let writeBuffer = BIO_new(BIO_s_mem())
        else {
            throw TLSError("Could not create the TLS session")
        }
        // The session owns both buffers from here on.
        SSL_set_bio(ssl, readBuffer, writeBuffer)
        SSL_set_connect_state(ssl)
        self.ssl = ssl
        self.readBuffer = readBuffer
        self.writeBuffer = writeBuffer

        // SNI must be a name, never an address.
        if !Self.isIPAddress(serverName) {
            serverName.withCString { name in
                _ = SSL_ctrl(ssl, SSL_CTRL_SET_TLSEXT_HOSTNAME, Int(TLSEXT_NAMETYPE_host_name), UnsafeMutableRawPointer(mutating: name))
            }
        }
        if !alpnProtocols.isEmpty {
            var wire: [UInt8] = []
            for proto in alpnProtocols {
                let bytes = Array(proto.utf8)
                guard !bytes.isEmpty, bytes.count <= 255 else { throw TLSError("Invalid ALPN protocol name") }
                wire.append(UInt8(bytes.count))
                wire.append(contentsOf: bytes)
            }
            // Unlike most OpenSSL calls, this one returns 0 on success.
            guard SSL_set_alpn_protos(ssl, wire, UInt32(wire.count)) == 0 else { throw TLSError("Could not set ALPN") }
        }
    }

    deinit {
        SSL_free(ssl)
    }

    /// Starts the handshake; send the returned `network` bytes.
    public func startHandshake() -> TLSOutput {
        var output = TLSOutput()
        guard !finished, !established else { return output }
        advanceHandshake(&output)
        drainNetwork(&output)
        return output
    }

    /// Takes bytes read from the socket.
    public func receive(_ data: Data) -> TLSOutput {
        var output = TLSOutput()
        guard !finished else { return output }
        let accepted = data.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.baseAddress, raw.count > 0 else { return 0 }
            return BIO_write(readBuffer, base, Int32(raw.count))
        }
        guard accepted == Int32(data.count) else {
            fail(&output, fallback: "Could not buffer received data")
            return output
        }
        if !established {
            advanceHandshake(&output)
            guard established, !finished else {
                drainNetwork(&output)
                return output
            }
        }
        readApplicationData(&output)
        drainNetwork(&output)
        return output
    }

    /// Encrypts application data; only valid after the handshake completed.
    public func encrypt(_ data: Data) -> TLSOutput {
        var output = TLSOutput()
        guard established, !finished, !data.isEmpty else {
            if !established, !finished { output.error = TLSError("The TLS handshake has not completed") }
            return output
        }
        ERR_clear_error()
        let written = data.withUnsafeBytes { raw -> Int32 in
            SSL_write(ssl, raw.baseAddress, Int32(raw.count))
        }
        if written != Int32(data.count) { fail(&output, fallback: "Could not encrypt data") }
        drainNetwork(&output)
        return output
    }

    /// Produces the close_notify alert for a clean shutdown.
    public func shutdown() -> TLSOutput {
        var output = TLSOutput()
        guard established, !finished else { return output }
        ERR_clear_error()
        _ = SSL_shutdown(ssl)
        finished = true
        drainNetwork(&output)
        return output
    }

    /// The certificates the server presented, leaf first, as DER.
    public func peerCertificates() -> [Data] {
        var certificates: [Data] = []
        if let chain = SSL_get_peer_cert_chain(ssl) {
            for index in 0..<max(OPENSSL_sk_num(chain), 0) {
                if let raw = OPENSSL_sk_value(chain, index), let der = Self.der(of: OpaquePointer(raw)) {
                    certificates.append(der)
                }
            }
        }
        if certificates.isEmpty, let leaf = SSL_get1_peer_certificate(ssl) {
            defer { X509_free(leaf) }
            if let der = Self.der(of: leaf) { certificates.append(der) }
        }
        return certificates
    }

    // MARK: Internals

    private func advanceHandshake(_ output: inout TLSOutput) {
        ERR_clear_error()
        let result = SSL_do_handshake(ssl)
        if result == 1 {
            established = true
            output.handshakeCompleted = true
            sessionInfo = currentSessionInfo()
            return
        }
        switch SSL_get_error(ssl, result) {
        case SSL_ERROR_WANT_READ, SSL_ERROR_WANT_WRITE:
            break
        default:
            fail(&output, fallback: "The TLS handshake failed")
        }
    }

    private func readApplicationData(_ output: inout TLSOutput) {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            ERR_clear_error()
            let count = SSL_read(ssl, &buffer, Int32(buffer.count))
            if count > 0 {
                output.application.append(contentsOf: buffer[0..<Int(count)])
                continue
            }
            switch SSL_get_error(ssl, count) {
            case SSL_ERROR_WANT_READ, SSL_ERROR_WANT_WRITE:
                return
            case SSL_ERROR_ZERO_RETURN:
                finished = true
                output.closedByPeer = true
                return
            default:
                fail(&output, fallback: "The TLS connection failed")
                return
            }
        }
    }

    /// Moves what OpenSSL wants to send (handshake records, alerts, encrypted data) out of its buffer.
    private func drainNetwork(_ output: inout TLSOutput) {
        while true {
            let pending = BIO_ctrl_pending(writeBuffer)
            guard pending > 0 else { return }
            var buffer = [UInt8](repeating: 0, count: pending)
            let count = BIO_read(writeBuffer, &buffer, Int32(buffer.count))
            guard count > 0 else { return }
            output.network.append(contentsOf: buffer[0..<Int(count)])
        }
    }

    private func fail(_ output: inout TLSOutput, fallback: String) {
        finished = true
        output.error = TLSError(Self.drainErrorQueue() ?? fallback)
    }

    private func currentSessionInfo() -> TLSSessionInfo {
        let version = String(cString: SSL_get_version(ssl))
        var cipher = "unknown"
        if let current = SSL_get_current_cipher(ssl), let name = SSL_CIPHER_get_name(current) {
            cipher = String(cString: name)
        }
        var selected: UnsafePointer<UInt8>?
        var length: UInt32 = 0
        SSL_get0_alpn_selected(ssl, &selected, &length)
        var alpn: String?
        if let selected, length > 0 {
            alpn = String(decoding: UnsafeBufferPointer(start: selected, count: Int(length)), as: UTF8.self)
        }
        return TLSSessionInfo(version: version, cipher: cipher, alpnProtocol: alpn)
    }

    private static func drainErrorQueue() -> String? {
        var lines: [String] = []
        while true {
            let code = ERR_get_error()
            if code == 0 { break }
            var buffer = [CChar](repeating: 0, count: 256)
            ERR_error_string_n(code, &buffer, buffer.count)
            lines.append(String(cString: buffer))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "; ")
    }

    private static func der(of certificate: OpaquePointer) -> Data? {
        let length = i2d_X509(certificate, nil)
        guard length > 0 else { return nil }
        var data = Data(count: Int(length))
        let written = data.withUnsafeMutableBytes { raw -> Int32 in
            var cursor = raw.bindMemory(to: UInt8.self).baseAddress
            return i2d_X509(certificate, &cursor)
        }
        return written == length ? data : nil
    }

    private static func isIPAddress(_ host: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
    }
}
