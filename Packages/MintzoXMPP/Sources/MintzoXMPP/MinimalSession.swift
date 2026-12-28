import Foundation
import Martin
import MintzoCore

/// The signed-in stream the extensions use: no presence, so the server keeps routing messages to the archive instead
/// of to a connection that lives for a few seconds.
@MainActor
enum MinimalSession {
    /// The stream could not be made ready.
    struct ConnectError: Error {
        var failure: ConnectionFailure
    }

    static func makeClient(jid: String, password: String, log: @escaping @Sendable (String) -> Void) -> (XMPPClient, EndpointSelector) {
        let client = XMPPClient()
        client.connectionConfiguration.userJid = BareJID(jid)
        client.connectionConfiguration.credentials = .password(password: password, authenticationName: nil, cache: nil)
        let selector = EndpointSelector()
        selector.onEvent = log
        ConnectorSetup.configure(client, domain: BareJID(jid).domain, selector: selector)
        return (client, selector)
    }

    /// Login, resource binding and service discovery: what every extension needs before anything else. With
    /// `streams`, the session the app left on the server is taken up instead of binding a new one.
    static func registerCore(
        on client: XMPPClient, appInfo: XMPPAccountSession.AppInfo, streams: SharedStreamManagement? = nil
    ) {
        let modules = client.modulesManager
        modules.register(SecureAuthModule(isEncrypted: { [weak client] in client.map(ConnectorSetup.isEncrypted) ?? false }))
        modules.register(StreamFeaturesModule())
        if let streams { modules.register(streams) }
        modules.register(SaslModule())
        let binder: ResourceBinderModule = streams?.binder ?? ResourceBinderModule()
        modules.register(binder)
        modules.register(SessionEstablishmentModule())
        modules.register(DiscoveryModule(identity: DiscoveryModule.Identity(category: "client", type: "phone", name: appInfo.name)))
    }

    /// Signs in, trying the server's other addresses when one cannot be reached, until `deadline`.
    static func connect(_ client: XMPPClient, selector: EndpointSelector, deadline: Date) async throws {
        // A stream that never gets ready would otherwise wait for ever.
        let watchdog = Task { [client] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            if !Task.isCancelled, client.state != .connected() { try? await client.disconnect(force: true) }
        }
        defer { watchdog.cancel() }

        while true {
            do {
                try await client.loginAndWait()
                // Martin carries on without TLS when the server's STARTTLS offer is stripped; nothing has been sent yet.
                guard ConnectorSetup.isEncrypted(client) else {
                    try? await client.disconnect(force: true)
                    throw XMPPClient.State.DisconnectionReason.none
                }
                selector.markWorking()
                return
            } catch let reason as XMPPClient.State.DisconnectionReason {
                let failure = XMPPAccountSession.failure(from: reason)
                guard failure.isTransportFailure, deadline > Date(), selector.markCurrentFailed() else {
                    throw ConnectError(failure: Date() >= deadline ? .timeout : failure)
                }
                // Martin publishes the new state before the client is ready for another login.
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    /// Whether the server answered a ping within `timeout`. An error reply counts: it proves the connection works.
    /// Martin's IQ continuation cannot be cancelled, so the ping and the timer race through a once-only gate.
    nonisolated static func ping(client: XMPPClient, domain: String, timeout: TimeInterval) async -> Bool {
        await raceDeadline(timeout, fallback: false) {
            do {
                try await client.module(.ping).ping(Martin.JID(domain))
                return true
            } catch {
                return (error as? XMPPError) != .remote_server_timeout
            }
        }
    }
}
