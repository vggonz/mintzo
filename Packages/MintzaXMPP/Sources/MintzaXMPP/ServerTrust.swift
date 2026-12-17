import Foundation
import Security

enum ServerTrust {
    /// Checks the certificate chain of an XMPP server against the domain the user signed in to.
    ///
    /// Martin's default check builds its policy with `SecPolicyCreateSSL(false, …)`, which is the policy for
    /// SSL *client* certificates. A server certificate has to be checked with the server policy.
    static func isTrusted(_ trust: SecTrust, domain: String) -> Bool {
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, domain as CFString))
        return SecTrustEvaluateWithError(trust, nil)
    }
}
