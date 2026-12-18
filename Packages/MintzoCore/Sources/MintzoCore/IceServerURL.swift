import Foundation

/// The URL WebRTC wants for a STUN or TURN server announced through External Service Discovery (XEP-0215).
public enum IceServerURL {
    /// Returns nil for services WebRTC cannot use: unknown types, TLS over UDP, and TURN without credentials.
    public static func make(type: String, host: String, port: UInt16?, transport: String?, hasUsername: Bool) -> String? {
        let type = type.lowercased()
        guard ["stun", "stuns", "turn", "turns"].contains(type) else { return nil }
        let transport = transport?.lowercased()
        if type.hasSuffix("s"), transport != "tcp" { return nil }
        if type.hasPrefix("turn"), !hasUsername { return nil }

        var url = "\(type):\(bracketed(host))"
        if let port { url += ":\(port)" }
        // STUN URLs may not carry a query (RFC 7064); WebRTC rejects the whole configuration if they do.
        if type.hasPrefix("turn"), let transport, transport == "udp" || transport == "tcp" {
            url += "?transport=\(transport)"
        }
        return url
    }

    private static func bracketed(_ host: String) -> String {
        host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    }
}
