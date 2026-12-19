import Foundation
import Martin

/// Martin's authentication module, except that it never starts signing in over a stream that isn't encrypted.
///
/// Martin 3.2.4 asks for STARTTLS only when the server lists it among the stream features and carries on to
/// authentication when it doesn't, so anyone on the path who strips that feature leaves the whole session, SASL
/// exchange included, in the clear.
final class SecureAuthModule: AuthModule {
    /// Why authentication was not attempted.
    struct Refused: LocalizedError {
        var errorDescription: String? { "the server didn't offer an encrypted connection" }
    }

    private let isEncrypted: () -> Bool

    init(isEncrypted: @escaping () -> Bool) {
        self.isEncrypted = isEncrypted
        super.init()
    }

    override func login() {
        guard isEncrypted() else {
            // Martin closes the stream when authentication ends in an error.
            update(state: .error(Refused()))
            return
        }
        super.login()
    }
}
