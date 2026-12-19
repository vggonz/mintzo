import Foundation
import Martin
import MintzoCore

/// What a successful registration produced, enough to sign in right away.
public struct NewAccount: Sendable, Equatable {
    public let domain: String
    /// `nil` when the server chose the name itself or didn't ask for one in a field called `username`.
    public let username: String?
    public let password: String?

    /// The address to sign in with, when the form held everything needed.
    public var jid: String? {
        guard let username, !username.isEmpty else { return nil }
        return "\(username)@\(domain)"
    }
}

/// Creates an account on a server before anyone is signed in (XEP-0077): connects without authenticating, reads the
/// registration form and sends the answers.
@MainActor
public final class AccountRegistrar {
    public let domain: String
    private let client = XMPPClient()
    private let selector = EndpointSelector()
    private let module = MintzoRegistrationModule()

    public init(domain: String) {
        self.domain = domain
        client.connectionConfiguration.userJid = BareJID(domain)
        ConnectorSetup.configure(client, domain: domain, selector: selector)
        let modules = client.modulesManager
        modules.register(StreamFeaturesModule())
        // Without a way to sign in, Martin treats a client that has this module as ready once the stream is up.
        modules.register(InBandRegistrationModule())
        modules.register(module)
    }

    /// The questions the server asks.
    public func loadForm() async throws -> RegistrationForm {
        try await connect()
        do {
            return try await module.fetchForm(from: domain)
        } catch {
            throw AccountFailure.from(error)
        }
    }

    /// Sends the answers. The same connection serves another attempt when the server refuses, for instance because the
    /// name is taken.
    public func submit(_ form: RegistrationForm) async throws -> NewAccount {
        try await connect()
        do {
            try await module.submit(form, to: domain)
        } catch {
            throw AccountFailure.from(error)
        }
        return NewAccount(domain: domain, username: form.value(of: "username"), password: form.value(of: "password"))
    }

    public func close() async {
        guard client.state != .disconnected() else { return }
        try? await client.disconnect(force: true)
    }

    // MARK: Connecting

    private func connect() async throws {
        if client.state == .connected() { return }
        // A stream that never gets ready would otherwise wait forever.
        let watchdog = Task { [client] in
            try? await Task.sleep(for: .seconds(25))
            if !Task.isCancelled, client.state != .connected() { try? await client.disconnect(force: true) }
        }
        defer { watchdog.cancel() }

        while true {
            do {
                try await client.loginAndWait()
                // Martin carries on without TLS when the server's STARTTLS offer is stripped; nothing has been sent yet.
                guard ConnectorSetup.isEncrypted(client) else {
                    selector.onEvent?("Refused to register: the server didn't offer an encrypted connection")
                    try? await client.disconnect(force: true)
                    throw XMPPClient.State.DisconnectionReason.none
                }
                selector.markWorking()
                return
            } catch let reason as XMPPClient.State.DisconnectionReason {
                let failure = XMPPAccountSession.failure(from: reason)
                guard failure.isTransportFailure, selector.markCurrentFailed() else {
                    throw AccountFailure(failure)
                }
                // Martin publishes the new state before the client is ready for another login.
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }
}
