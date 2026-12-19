import Foundation
import Martin

enum ConnectorSetup {
    /// Points a client at the server through the OpenSSL transport, trusting only what `ServerTrust` accepts.
    static func configure(_ client: XMPPClient, domain: String, selector: EndpointSelector) {
        client.connectionConfiguration.modifyConnectorOptions(type: SocketConnectorNetwork.Options.self) { options in
            options.connectionTimeout = 10
            options.dnsResolver = selector
            // Martin's default connector is built on SecureTransport and cannot speak TLS 1.3.
            options.networkProcessorProviders = [OpenSSLProcessorProvider(log: { selector.onEvent?($0) })]
            // Start the socket right away instead of with the first write, so a failure is reported as one.
            options.enableTcpFastOpen = false
            options.sslCertificateValidation = .customValidator { trust in
                let trusted = ServerTrust.isTrusted(trust, domain: domain)
                selector.onEvent?("Server certificate \(trusted ? "accepted" : "rejected")")
                return trusted
            }
        }
    }

    /// Whether the stream is wrapped in TLS, from the start (Direct TLS) or after STARTTLS.
    static func isEncrypted(_ client: XMPPClient) -> Bool {
        client.connector?.activeFeatures.contains(.TLS) ?? false
    }
}
