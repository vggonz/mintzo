import Foundation

/// An `xmpp:` link (RFC 5122, XEP-0147): an address plus what to do with it.
///
/// Links come from other apps, web pages and messages, so they are untrusted input: parsing never acts on anything,
/// does bounded work, and gives up (nil) on anything it cannot read. What to do with a link, and whether to ask the
/// user first, is up to the caller.
public struct XMPPLink: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        /// Open a conversation (`xmpp:romeo@example.net` or `?message`).
        case message
        /// Join a room (`?join`, with its password if the link carries one).
        case join(password: String?)
        /// Add a contact (`?roster` or `?subscribe`, with the name it suggests).
        case roster(name: String?)
        /// Check the contact's OMEMO fingerprints (`?omemo-sid-<id>=<hex>`).
        case omemo([OMEMOFingerprint.ScannedKey])
        /// A query type Mintzo does not handle, such as `register` or `pubsub`.
        case unsupported(String)
    }

    /// The bare address the link is about, in lower case.
    public let jid: String
    /// The account the link says should act (`xmpp://account@host/jid`), when it names one. Informational only.
    public let account: String?
    public let action: Action

    /// Whether the address names a person or a room (`name@host`) and not just a server.
    public var hasLocalPart: Bool { jid.contains("@") }

    /// Anything longer is not a link someone shared, and bounds the work done on a hostile one.
    private static let maxLength = 2048
    private static let maxItems = 16
    private static let maxFingerprints = 8
    private static let maxValueLength = 256

    private static let scheme = "xmpp:"

    /// Why a piece of text is not an `xmpp:` link: the step that gave up, as a short word for the diagnostics log.
    public enum Failure: String, Error, Sendable, Equatable {
        case tooLong = "too-long"
        case noScheme = "no-scheme"
        case badEscape = "bad-percent-encoding"
        case noAddress = "no-address"
        case badAddress = "bad-address"
        case forbiddenInUser = "forbidden-in-user"
        case badDomain = "bad-domain"
        case emptyDomainLabel = "empty-domain-label"
    }

    public static func parse(_ text: String) -> XMPPLink? {
        try? read(text).get()
    }

    /// The step that makes `parse` give up on `text`, or nil when it reads as a link.
    public static func failure(of text: String) -> Failure? {
        if case .failure(let failure) = read(text) { return failure }
        return nil
    }

    private static func read(_ text: String) -> Result<XMPPLink, Failure> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= maxLength else { return .failure(.tooLong) }
        var rest = Substring(trimmed)
        func startsWithScheme() -> Bool { rest.prefix(scheme.count).lowercased() == scheme }
        guard startsWithScheme() else { return .failure(.noScheme) }
        // `xmpp:xmpp:room@example.org` is a link pasted after its own scheme.
        while startsWithScheme() { rest = rest.dropFirst(scheme.count) }
        if let fragment = rest.firstIndex(of: "#") { rest = rest[..<fragment] }

        var path = rest
        var query: Substring = ""
        if let mark = rest.firstIndex(of: "?") {
            path = rest[..<mark]
            query = rest[rest.index(after: mark)...]
        }

        var account: String?
        if path.hasPrefix("//") {
            // `xmpp://account@host/romeo@example.net`: what comes before the first slash names the acting account.
            let authority = path.dropFirst(2)
            if let slash = authority.firstIndex(of: "/") {
                guard let named = String(authority[..<slash]).removingPercentEncoding else { return .failure(.badEscape) }
                switch bareAddress(named) {
                case .success(let address): account = address
                case .failure(let failure): return .failure(failure)
                }
                path = authority[authority.index(after: slash)...]
            } else if authority.contains("@") {
                // `xmpp://room@example.org?join`: written like a web address, it names the target and nobody acts.
                path = authority
            } else {
                return .failure(.noAddress)
            }
        }
        // A closing slash (`xmpp:room@example.org/`) is a habit from web addresses, not an empty resource.
        while path.hasSuffix("/") { path = path.dropLast() }
        guard let decoded = String(path).removingPercentEncoding else { return .failure(.badEscape) }
        switch bareAddress(decoded) {
        case .success(let jid): return .success(XMPPLink(jid: jid, account: account, action: action(from: query)))
        case .failure(let failure): return .failure(failure)
        }
    }

    private static func action(from query: Substring) -> Action {
        var flags: [String] = []
        var values: [String: String] = [:]
        var fingerprints: [OMEMOFingerprint.ScannedKey] = []
        let items = query.split(whereSeparator: { $0 == ";" || $0 == "&" }).prefix(maxItems)
        for item in items {
            // Only the first `=` separates a name from its value; the value may contain more.
            guard let equals = item.firstIndex(of: "=") else {
                flags.append(decoded(item).lowercased())
                continue
            }
            let name = decoded(item[..<equals]).lowercased()
            let value = decoded(item[item.index(after: equals)...])
            if name.hasPrefix(OMEMOFingerprint.parameterPrefix) {
                if fingerprints.count < maxFingerprints,
                    let key = OMEMOFingerprint.scannedKey(parameter: name, value: value) {
                    fingerprints.append(key)
                }
            } else if values[name] == nil {
                values[name] = value
            }
        }

        func value(_ name: String) -> String? {
            guard let text = values[name]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                text.count <= maxValueLength
            else { return nil }
            return text
        }

        if flags.contains("join") {
            let password = values["password"].flatMap { $0.isEmpty || $0.count > maxValueLength ? nil : $0 }
            return .join(password: password)
        }
        if flags.contains("roster") || flags.contains("subscribe") { return .roster(name: value("name")) }
        if !fingerprints.isEmpty { return .omemo(fingerprints) }
        if flags.isEmpty || flags.contains("message") { return .message }
        return .unsupported(String(flags[0].prefix(32)))
    }

    private static func decoded<S: StringProtocol>(_ text: S) -> String {
        let raw = String(text)
        return raw.removingPercentEncoding ?? raw
    }

    /// The bare, lower-case address in a piece of text, or the reason it does not look like one.
    private static func bareAddress(_ text: String) -> Result<String, Failure> {
        guard !text.isEmpty else { return .failure(.noAddress) }
        guard let jid = JID(text) else { return .failure(.badAddress) }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(CharacterSet(charactersIn: "\"&'/:<>@"))
        if let local = jid.local, local.unicodeScalars.contains(where: forbidden.contains) { return .failure(.forbiddenInUser) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        guard jid.domain.unicodeScalars.allSatisfy(allowed.contains) else { return .failure(.badDomain) }
        guard !jid.domain.split(separator: ".", omittingEmptySubsequences: false).contains(where: \.isEmpty) else {
            return .failure(.emptyDomainLabel)
        }
        return .success(jid.bareString)
    }
}
