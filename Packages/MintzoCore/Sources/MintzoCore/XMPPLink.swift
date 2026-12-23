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

    private static let scheme = "xmpp"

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

    /// A `Failure` with what the reading knew when it gave up: the part it was checking (`user`, `domain`, `resource`,
    /// `account` or `address` for the whole), the character it refused with its place in that part (counted in Unicode
    /// scalars from 0), and the pieces it had read. For the diagnostics log, which only ever shows their shape.
    public struct Rejection: Error, Sendable, Equatable {
        public var failure: Failure
        public var part: String?
        public var scalar: Unicode.Scalar?
        public var offset: Int?
        public var user: String?
        public var domain: String?
        public var query: String?

        init(
            _ failure: Failure, part: String? = nil, scalar: Unicode.Scalar? = nil, offset: Int? = nil, user: String? = nil,
            domain: String? = nil
        ) {
            self.failure = failure
            self.part = part
            self.scalar = scalar
            self.offset = offset
            self.user = user
            self.domain = domain
        }
    }

    public static func parse(_ text: String) -> XMPPLink? {
        try? read(text).get()
    }

    /// The step that makes `parse` give up on `text`, or nil when it reads as a link.
    public static func failure(of text: String) -> Failure? {
        rejection(of: text)?.failure
    }

    /// What made `parse` give up on `text`, or nil when it reads as a link.
    public static func rejection(of text: String) -> Rejection? {
        if case .failure(let rejection) = read(text) { return rejection }
        return nil
    }

    private static func read(_ text: String) -> Result<XMPPLink, Rejection> {
        let trimmed = LinkText.trimmed(text)
        guard trimmed.utf8.count <= maxLength else { return .failure(Rejection(.tooLong)) }
        guard let reference = URIReference(parsing: collapsingRepeatedScheme(trimmed)), reference.scheme == scheme else {
            return .failure(Rejection(.noScheme))
        }
        return interpret(reference).mapError { rejection in
            var rejection = rejection
            rejection.query = reference.query
            return rejection
        }
    }

    /// `xmpp:xmpp:room@example.org` is a link pasted after its own scheme: the repeats are dropped.
    private static func collapsingRepeatedScheme(_ text: String) -> String {
        var scalars = Array(text.unicodeScalars)
        let length = scheme.unicodeScalars.count + 1
        func startsWithScheme(at start: Int) -> Bool {
            guard start + length <= scalars.count else { return false }
            return LinkText.string(scalars[start..<start + length]).lowercased() == scheme + ":"
        }
        guard startsWithScheme(at: 0) else { return text }
        while startsWithScheme(at: length) { scalars.removeFirst(length) }
        return LinkText.string(scalars[...])
    }

    private static func interpret(_ reference: URIReference) -> Result<XMPPLink, Rejection> {
        var account: String?
        var target = reference.path
        if let authority = reference.authority {
            // `xmpp://account@host/romeo@example.net`: what comes before the first slash names the acting account.
            let named = LinkText.droppingTrailing("/", from: LinkText.droppingLeading("/", from: reference.path))
            if !named.isEmpty {
                guard let decodedAccount = PercentEncoding.decode(authority) else {
                    return .failure(Rejection(.badEscape, part: "account"))
                }
                switch bareAddress(decodedAccount) {
                case .success(let address): account = address
                case .failure(let rejection): return .failure(rejection)
                }
                target = named
            } else if authority.unicodeScalars.contains("@") {
                // `xmpp://room@example.org?join`: written like a web address, it names the target and nobody acts.
                target = authority
            } else {
                return .failure(Rejection(.noAddress))
            }
        }
        // A closing slash (`xmpp:room@example.org/`) is a habit from web addresses, not an empty resource.
        target = LinkText.droppingTrailing("/", from: target)
        guard let decoded = PercentEncoding.decode(target) else { return .failure(Rejection(.badEscape, part: "address")) }
        switch bareAddress(decoded) {
        case .success(let jid):
            return .success(XMPPLink(jid: jid, account: account, action: action(from: Substring(reference.query ?? ""))))
        case .failure(let rejection):
            return .failure(rejection)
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
            guard let raw = values[name] else { return nil }
            let text = LinkText.trimmed(raw)
            guard !text.isEmpty, text.count <= maxValueLength else { return nil }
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
        return PercentEncoding.decode(raw) ?? raw
    }

    /// The most a part of an address (user, domain or resource) may take, in UTF-8 bytes (RFC 7622).
    private static let maxPartBytes = 1023

    /// The bare, lower-case address in a piece of text (`user@domain`, with an optional `/resource` that is dropped),
    /// or the reason it does not look like one. It is read on the Unicode scalars, not on `Character`s or Foundation
    /// character sets, so what it accepts does not depend on the platform.
    private static func bareAddress(_ text: String) -> Result<String, Rejection> {
        guard !text.isEmpty else { return .failure(Rejection(.noAddress)) }
        let scalars = Array(text.unicodeScalars)
        var main = scalars[...]
        var resource: ArraySlice<Unicode.Scalar>?
        if let slash = scalars.firstIndex(of: "/") {
            main = scalars[..<slash]
            resource = scalars[(slash + 1)...]
        }
        var user: ArraySlice<Unicode.Scalar>?
        var host = main
        if let at = main.firstIndex(of: "@") {
            user = main[..<at]
            host = main[(at + 1)...]
        }
        let userText = user.map(LinkText.string)
        let domainText = LinkText.string(host)
        func reject(_ failure: Failure, in part: String, scalar: Unicode.Scalar? = nil, at offset: Int? = nil) -> Result<String, Rejection> {
            .failure(Rejection(failure, part: part, scalar: scalar, offset: offset, user: userText, domain: domainText))
        }

        if let resource, resource.isEmpty || LinkText.string(resource).utf8.count > maxPartBytes {
            return reject(.badAddress, in: "resource")
        }
        if let user, user.isEmpty || userText?.utf8.count ?? 0 > maxPartBytes { return reject(.badAddress, in: "user") }
        if host.isEmpty || domainText.utf8.count > maxPartBytes || host.contains("@") { return reject(.badAddress, in: "domain") }
        if let user, let bad = user.firstIndex(where: LinkText.isForbiddenInUser) {
            return reject(.forbiddenInUser, in: "user", scalar: user[bad], at: bad - user.startIndex)
        }
        if let bad = host.firstIndex(where: { !LinkText.isDomainCharacter($0) }) {
            return reject(.badDomain, in: "domain", scalar: host[bad], at: bad - host.startIndex)
        }
        if host.split(separator: ".", omittingEmptySubsequences: false).contains(where: \.isEmpty) {
            return reject(.emptyDomainLabel, in: "domain")
        }
        return .success((userText.map { $0.lowercased() + "@" } ?? "") + domainText.lowercased())
    }
}
