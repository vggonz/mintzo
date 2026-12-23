import Foundation

/// A `mailto:` link (RFC 6068) reduced to the one thing that is safe to act on: a single e-mail address.
///
/// Links come from messages other people wrote, so the system mail composer is only ever given `mailto:` plus that
/// address. Everything else a link may carry (`?cc=`, `?bcc=`, `?subject=`, `?body=`, a list of addresses) is dropped,
/// and anything that is not exactly one plain ASCII address is not a link at all.
public struct MailtoLink: Sendable, Equatable {
    /// The address, with the domain in lower case.
    public let address: String
    /// What to hand to the system: `mailto:` and the address.
    public let url: URL

    private static let scheme = "mailto"
    private static let maxUserLength = 64
    private static let maxDomainLength = 253
    private static let maxLabelLength = 63

    /// Why a piece of text is not a `mailto:` link: the step that gave up, as a short word for the diagnostics log.
    public enum Failure: String, Error, Sendable, Equatable {
        case tooLong = "too-long"
        case noScheme = "no-scheme"
        case badEscape = "bad-percent-encoding"
        case noAddress = "no-address"
        case badUser = "bad-user"
        case badDomain = "bad-domain"
    }

    public static func parse(_ text: String) -> MailtoLink? {
        try? read(text).get()
    }

    /// The step that makes `parse` give up on `text`, or nil when it reads as a link.
    public static func failure(of text: String) -> Failure? {
        if case .failure(let failure) = read(text) { return failure }
        return nil
    }

    private static func read(_ text: String) -> Result<MailtoLink, Failure> {
        let trimmed = LinkText.trimmed(text)
        guard trimmed.utf8.count <= URIReference.maxLength else { return .failure(.tooLong) }
        guard let reference = URIReference(parsing: trimmed), reference.scheme == scheme else { return .failure(.noScheme) }
        guard reference.authority == nil, !reference.path.isEmpty else { return .failure(.noAddress) }
        guard let decoded = PercentEncoding.decode(reference.path) else { return .failure(.badEscape) }

        let scalars = Array(decoded.unicodeScalars)
        guard let at = scalars.firstIndex(of: "@") else { return .failure(.noAddress) }
        let user = scalars[..<at]
        let domain = scalars[(at + 1)...]
        guard isUser(user) else { return .failure(.badUser) }
        guard isDomain(domain) else { return .failure(.badDomain) }
        let address = LinkText.string(user) + "@" + LinkText.string(domain).lowercased()
        guard let url = URL(string: scheme + ":" + address) else { return .failure(.badUser) }
        return .success(MailtoLink(address: address, url: url))
    }

    /// 1 to 64 of letters, digits and `. _ + -`, with no dot at either end and no two in a row.
    private static func isUser(_ user: ArraySlice<Unicode.Scalar>) -> Bool {
        guard !user.isEmpty, user.count <= maxUserLength, user.first != ".", user.last != "." else { return false }
        var previousDot = false
        for scalar in user {
            guard LinkText.isASCIILetter(scalar) || LinkText.isASCIIDigit(scalar) || "._+-".unicodeScalars.contains(scalar) else {
                return false
            }
            if scalar == "." {
                if previousDot { return false }
                previousDot = true
            } else {
                previousDot = false
            }
        }
        return true
    }

    /// At least two dot-separated labels of ASCII letters, digits and `-` (not at either end), the last not all digits.
    private static func isDomain(_ domain: ArraySlice<Unicode.Scalar>) -> Bool {
        guard !domain.isEmpty, domain.count <= maxDomainLength else { return false }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= maxLabelLength, label.first != "-", label.last != "-" else { return false }
            guard label.allSatisfy({ LinkText.isASCIILetter($0) || LinkText.isASCIIDigit($0) || $0 == "-" }) else { return false }
        }
        return !(labels.last?.allSatisfy(LinkText.isASCIIDigit) ?? true)
    }
}
