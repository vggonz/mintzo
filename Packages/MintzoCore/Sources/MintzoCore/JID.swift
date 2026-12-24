import Foundation

/// Simplified Jabber ID (RFC 7622): lowercases the local part and the domain.
/// Does not apply full PRECIS; good enough for common JIDs.
public struct JID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let local: String?
    public let domain: String
    public let resource: String?

    public init?(local: String?, domain: String, resource: String? = nil) {
        let local = local?.isEmpty == true ? nil : local
        let resource = resource?.isEmpty == true ? nil : resource
        guard Self.isValidPart(domain), !domain.contains("@"), !domain.contains("/") else { return nil }
        if let local {
            guard Self.isValidPart(local), !local.contains("@"), !local.contains("/") else { return nil }
        }
        if let resource {
            guard Self.isValidPart(resource) else { return nil }
        }
        self.local = local?.lowercased()
        self.domain = domain.lowercased()
        self.resource = resource
    }

    public init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var rest = Substring(trimmed)
        var resource: String?
        if let slash = rest.firstIndex(of: "/") {
            resource = String(rest[rest.index(after: slash)...])
            rest = rest[..<slash]
            guard resource?.isEmpty == false else { return nil }
        }
        var local: String?
        if let at = rest.firstIndex(of: "@") {
            local = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
            guard local?.isEmpty == false else { return nil }
        }
        self.init(local: local, domain: String(rest), resource: resource)
    }

    private init(normalizedLocal local: String?, domain: String, resource: String?) {
        self.local = local
        self.domain = domain
        self.resource = resource
    }

    /// The parts are already normalized, so no validation is repeated: lowercasing can grow a part past the
    /// length limit (e.g. "İ" becomes three bytes), which made re-validation fail for a crafted JID.
    public var bare: JID {
        resource == nil ? self : JID(normalizedLocal: local, domain: domain, resource: nil)
    }

    public var isBare: Bool { resource == nil }

    public var bareString: String {
        if let local { return "\(local)@\(domain)" }
        return domain
    }

    public var description: String {
        if let resource { return "\(bareString)/\(resource)" }
        return bareString
    }

    public func with(resource: String?) -> JID? {
        let resource = resource?.isEmpty == true ? nil : resource
        if let resource, !Self.isValidPart(resource) { return nil }
        return JID(normalizedLocal: local, domain: domain, resource: resource)
    }

    private static func isValidPart(_ part: String) -> Bool {
        !part.isEmpty && part.utf8.count <= 1023
    }
}
