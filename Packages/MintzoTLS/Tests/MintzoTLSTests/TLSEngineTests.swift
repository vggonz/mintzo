import Foundation
import MintzoTLS
import XCTest

#if canImport(Glibc)
import Glibc
private let streamSocketType = Int32(SOCK_STREAM.rawValue)
#else
import Darwin
private let streamSocketType = SOCK_STREAM
#endif

/// Real handshakes against `openssl s_server` on the loopback interface.
final class TLSEngineTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mintzo-tls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { [directory] in try? FileManager.default.removeItem(at: directory!) }
    }

    func testTLS13HandshakeNegotiatesProtocolAndExchangesData() throws {
        let port = try startServer(arguments: ["-tls1_3", "-alpn", "xmpp-client"])
        let engine = try TLSEngine(serverName: "localhost", alpnProtocols: ["xmpp-client"])
        let socket = try TestSocket(port: port)

        let done = try handshake(engine, over: socket)
        XCTAssertNil(done.error)
        XCTAssertTrue(done.handshakeCompleted)
        XCTAssertEqual(engine.sessionInfo?.version, "TLSv1.3")
        XCTAssertEqual(engine.sessionInfo?.alpnProtocol, "xmpp-client")
        XCTAssertFalse(engine.sessionInfo?.cipher.isEmpty ?? true)

        let expectedLeaf = try Data(contentsOf: directory.appendingPathComponent("cert.der"))
        XCTAssertEqual(engine.peerCertificates().first, expectedLeaf)

        socket.transmit(engine.encrypt(Data("GET / HTTP/1.0\r\n\r\n".utf8)).network)
        XCTAssertTrue(try readResponse(engine, over: socket).contains("HTTP/1.0 200 ok"))
    }

    func testTLS12HandshakeStillWorks() throws {
        let port = try startServer(arguments: ["-tls1_2"])
        let engine = try TLSEngine(serverName: "localhost")
        let socket = try TestSocket(port: port)

        XCTAssertNil(try handshake(engine, over: socket).error)
        XCTAssertEqual(engine.sessionInfo?.version, "TLSv1.2")
        XCTAssertNil(engine.sessionInfo?.alpnProtocol)

        socket.transmit(engine.encrypt(Data("GET / HTTP/1.0\r\n\r\n".utf8)).network)
        XCTAssertTrue(try readResponse(engine, over: socket).contains("HTTP/1.0 200 ok"))
    }

    func testMinimumVersionRejectsOlderServers() throws {
        let port = try startServer(arguments: ["-tls1_2"])
        let engine = try TLSEngine(serverName: "localhost", minimumVersion: .tls13)
        let socket = try TestSocket(port: port)

        let done = try handshake(engine, over: socket)
        XCTAssertFalse(done.handshakeCompleted)
        XCTAssertTrue(done.error?.message.lowercased().contains("protocol version") ?? false, "\(String(describing: done.error))")
        XCTAssertNil(engine.sessionInfo)
    }

    func testShutdownSendsAnAlert() throws {
        let port = try startServer(arguments: ["-tls1_3"])
        let engine = try TLSEngine(serverName: "localhost")
        let socket = try TestSocket(port: port)
        XCTAssertNil(try handshake(engine, over: socket).error)

        XCTAssertFalse(engine.shutdown().network.isEmpty)
        XCTAssertTrue(engine.encrypt(Data("late".utf8)).network.isEmpty)
    }

    func testPlainTextInsteadOfTLSFailsTheHandshake() throws {
        let engine = try TLSEngine(serverName: "localhost")
        XCTAssertFalse(engine.startHandshake().network.isEmpty)

        let output = engine.receive(Data("<stream:error><not-authorized/></stream:error>".utf8))
        XCTAssertNotNil(output.error)
        XCTAssertFalse(output.handshakeCompleted)
    }

    func testEncryptBeforeHandshakeIsAnError() throws {
        let engine = try TLSEngine(serverName: "localhost")
        XCTAssertNotNil(engine.encrypt(Data("early".utf8)).error)
    }

    func testIPAddressesAreAcceptedAsServerNames() throws {
        let engine = try TLSEngine(serverName: "192.168.0.215")
        XCTAssertFalse(engine.startHandshake().network.isEmpty)
    }

    // MARK: Helpers

    private func handshake(_ engine: TLSEngine, over socket: TestSocket) throws -> TLSOutput {
        var output = engine.startHandshake()
        socket.transmit(output.network)
        while !output.handshakeCompleted, output.error == nil {
            guard let chunk = socket.readAvailable() else {
                XCTFail("The server closed the connection or timed out during the handshake")
                return output
            }
            output = engine.receive(chunk)
            socket.transmit(output.network)
        }
        return output
    }

    private func readResponse(_ engine: TLSEngine, over socket: TestSocket) throws -> String {
        var text = ""
        while !text.contains("200 ok"), let chunk = socket.readAvailable() {
            let output = engine.receive(chunk)
            XCTAssertNil(output.error)
            socket.transmit(output.network)
            text += String(decoding: output.application, as: UTF8.self)
        }
        return text
    }

    /// Starts `openssl s_server -www` with a throwaway certificate and returns its port.
    private func startServer(arguments: [String]) throws -> UInt16 {
        let key = directory.appendingPathComponent("key.pem").path
        let cert = directory.appendingPathComponent("cert.pem").path
        let der = directory.appendingPathComponent("cert.der").path
        try runOpenSSL([
            "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
            "-keyout", key, "-out", cert, "-days", "1", "-subj", "/CN=localhost",
            "-addext", "subjectAltName=DNS:localhost",
        ])
        try runOpenSSL(["x509", "-in", cert, "-outform", "DER", "-out", der])

        let port = try Self.freePort()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["openssl", "s_server", "-accept", "127.0.0.1:\(port)", "-cert", cert, "-key", key, "-www"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        addTeardownBlock {
            process.terminate()
            process.waitUntilExit()
        }

        for _ in 0..<100 {
            if (try? TestSocket(port: port)) != nil { return port }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw XCTSkip("openssl s_server did not start")
    }

    private func runOpenSSL(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["openssl"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw XCTSkip("openssl is not available")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw XCTSkip("openssl \(arguments[0]) failed") }
    }

    private static func freePort() throws -> UInt16 {
        let descriptor = socket(AF_INET, streamSocketType, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { throw XCTSkip("no free port") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        return UInt16(bigEndian: address.sin_port)
    }
}

/// A blocking loopback TCP client with a read timeout.
private final class TestSocket {
    private let descriptor: Int32

    init(port: UInt16) throws {
        descriptor = socket(AF_INET, streamSocketType, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            close(descriptor)
            throw POSIXError(.ECONNREFUSED)
        }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit {
        close(descriptor)
    }

    func transmit(_ data: Data) {
        var offset = 0
        while offset < data.count {
            let sent = data.withUnsafeBytes { raw in
                send(descriptor, raw.baseAddress! + offset, raw.count - offset, 0)
            }
            guard sent > 0 else { return }
            offset += sent
        }
    }

    /// The next chunk from the peer, or nil when it closed the connection or nothing arrived in time.
    func readAvailable() -> Data? {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        let count = recv(descriptor, &buffer, buffer.count, 0)
        return count > 0 ? Data(buffer[0..<count]) : nil
    }
}
