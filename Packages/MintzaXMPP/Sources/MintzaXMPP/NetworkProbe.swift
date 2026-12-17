import Foundation
import Network

/// Low-level reachability checks run after a failed sign-in, to tell DNS, firewall, port and path problems apart.
/// Results are short human-readable lines for the connection log.
enum NetworkProbe {
    /// Numeric addresses `host` resolves to, as the system resolver sees them.
    static func addresses(of host: String, timeout: TimeInterval = 8) async -> String {
        await withCheckedContinuation { continuation in
            let gate = OnceGate()
            DispatchQueue.global().async {
                let text = lookup(host)
                if gate.claim() { continuation.resume(returning: text) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if gate.claim() { continuation.resume(returning: "no answer within \(Int(timeout)) s") }
            }
        }
    }

    private static func lookup(_ host: String) -> String {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var head: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &head)
        guard status == 0, let first = head else {
            return "lookup failed (\(String(cString: gai_strerror(status))))"
        }
        defer { freeaddrinfo(head) }

        var found: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            var buffer = [CChar](repeating: 0, count: 1025)
            let length = socklen_t(buffer.count)
            let code = getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &buffer, length, nil, 0, NI_NUMERICHOST)
            if code == 0 {
                let text = String(cString: buffer)
                if !found.contains(text) { found.append(text) }
            }
            cursor = info.pointee.ai_next
        }
        return found.isEmpty ? "no addresses" : found.joined(separator: ", ")
    }

    /// Whether a plain TCP connection to `host:port` can be opened.
    static func tcp(host: String, port: Int, timeout: TimeInterval = 6) async -> String {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return "invalid port" }
        return await withCheckedContinuation { continuation in
            let gate = OnceGate()
            let start = Date()
            let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            let queue = DispatchQueue(label: "mintza.probe.tcp")

            let finish: @Sendable (String) -> Void = { text in
                guard gate.claim() else { return }
                connection.cancel()
                continuation.resume(returning: text)
            }
            let elapsed: @Sendable () -> String = { String(format: "%.1f s", Date().timeIntervalSince(start)) }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish("connected in \(elapsed())")
                case .waiting(let error):
                    finish("not reachable after \(elapsed()): \(describe(error))")
                case .failed(let error):
                    finish("failed after \(elapsed()): \(describe(error))")
                default:
                    break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) { finish("no answer within \(Int(timeout)) s") }
            connection.start(queue: queue)
        }
    }

    /// Network interfaces and address families the system currently offers.
    static func describe(_ path: NWPath) -> String {
        let interfaces: [(NWInterface.InterfaceType, String)] = [
            (.wifi, "Wi-Fi"), (.cellular, "cellular"), (.wiredEthernet, "ethernet"), (.other, "other/VPN"),
        ]
        let used = interfaces.filter { path.usesInterfaceType($0.0) }.map(\.1)
        let families = [path.supportsIPv4 ? "IPv4" : nil, path.supportsIPv6 ? "IPv6" : nil].compactMap { $0 }
        return "\(path.status), \(used.isEmpty ? "no interface" : used.joined(separator: " + ")), \(families.joined(separator: " + "))"
    }

    private static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code): "\(String(cString: strerror(code.rawValue))) (POSIX \(code.rawValue))"
        case .dns(let code): "DNS error \(code)"
        case .tls(let status): "TLS error \(status)"
        @unknown default: "\(error)"
        }
    }
}

/// Lets only the first of several racing callbacks proceed.
final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}
