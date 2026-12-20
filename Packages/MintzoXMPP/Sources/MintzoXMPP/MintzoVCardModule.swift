import Foundation
import Martin
import MintzoCore

/// vCards (XEP-0054 vcard-temp, XEP-0292 vCard 4): reads anyone's card and edits our own without losing what Mintzo
/// doesn't show (photo, postal address, name parts...). The server's own format is tried first, vcard-temp being the
/// one every server and client speaks.
final class MintzoVCardModule: XmppModuleBase, XmppModule {
    static let ID = "mintzo:vcard"
    static let IDENTIFIER = XmppModuleIdentifier<MintzoVCardModule>()

    let criteria = Criteria.empty()
    let features = [String]()

    func process(stanza: Stanza) throws {
        throw ErrorCondition.feature_not_implemented
    }

    enum Format {
        case temp
        case v4

        var rootName: String { self == .temp ? "vCard" : "vcard" }
        var namespace: String { self == .temp ? "vcard-temp" : "urn:ietf:params:xml:ns:vcard-4.0" }

        /// How each field of `ContactCard` is written: the element, the element inside it holding the value, and a
        /// prefix the value carries there.
        var mappings: [Mapping] {
            switch self {
            case .temp:
                return [
                    Mapping("FN", nil, \.fullName), Mapping("NICKNAME", nil, \.nickname), Mapping("BDAY", nil, \.birthday),
                    Mapping("TITLE", nil, \.title), Mapping("DESC", nil, \.note), Mapping("URL", nil, \.website),
                    Mapping("EMAIL", "USERID", \.email), Mapping("TEL", "NUMBER", \.phone),
                    Mapping("ORG", "ORGNAME", \.organization),
                ]
            case .v4:
                return [
                    Mapping("fn", "text", \.fullName), Mapping("nickname", "text", \.nickname),
                    Mapping("bday", "date", \.birthday), Mapping("title", "text", \.title),
                    Mapping("note", "text", \.note), Mapping("url", "uri", \.website),
                    Mapping("email", "text", \.email), Mapping("tel", "uri", \.phone, prefix: "tel:"),
                    Mapping("org", "text", \.organization),
                ]
            }
        }
    }

    struct Mapping {
        let element: String
        let inner: String?
        let field: WritableKeyPath<ContactCard, String>
        let prefix: String

        init(_ element: String, _ inner: String?, _ field: WritableKeyPath<ContactCard, String>, prefix: String = "") {
            self.element = element
            self.inner = inner
            self.field = field
            self.prefix = prefix
        }
    }

    struct Fetched {
        var card: ContactCard
        var root: Element
        var format: Format
    }

    // MARK: Reading

    /// The card of `jid`, or ours when `jid` is `nil`.
    func fetch(from jid: Martin.JID?) async throws -> Fetched {
        do {
            return try await fetch(from: jid, format: .temp)
        } catch let error as XMPPError {
            switch error.errorCondition {
            case .service_unavailable, .feature_not_implemented, .bad_request:
                return try await fetch(from: jid, format: .v4)
            default:
                throw error
            }
        }
    }

    private func fetch(from jid: Martin.JID?, format: Format) async throws -> Fetched {
        let iq = Iq()
        iq.type = .get
        iq.to = jid
        iq.addChild(Element(name: format.rootName, xmlns: format.namespace))
        do {
            let response = try await write(iq: iq, timeout: 15)
            let root = response.findChild(name: format.rootName, xmlns: format.namespace)
                ?? Element(name: format.rootName, xmlns: format.namespace)
            return Fetched(card: Self.card(from: root, format: format), root: root, format: format)
        } catch let error as XMPPError where error.errorCondition == .item_not_found {
            // Servers that keep no card for an account say so with an error rather than an empty card.
            return Fetched(card: ContactCard(), root: Element(name: format.rootName, xmlns: format.namespace), format: format)
        }
    }

    static func card(from root: Element, format: Format) -> ContactCard {
        var card = ContactCard()
        for mapping in format.mappings {
            guard let element = root.findChild(name: mapping.element) else { continue }
            let holder = mapping.inner.flatMap { element.findChild(name: $0) } ?? element
            var text = (holder.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !mapping.prefix.isEmpty, text.lowercased().hasPrefix(mapping.prefix) { text.removeFirst(mapping.prefix.count) }
            if mapping.element.lowercased() == "bday" { text = birthday(from: text) }
            card[keyPath: mapping.field] = text
        }
        return card
    }

    /// Cards may hold a time after the date; only a plain date is edited here.
    private static func birthday(from text: String) -> String {
        let date = String(text.prefix(10))
        return ContactCard.isValidBirthday(date) ? date : ""
    }

    /// The pictures inside a card, in the order it lists them. Photos that are not embedded are left out.
    static func photos(in root: Element, format: Format) -> [Data] {
        switch format {
        case .temp:
            return root.getChildren(name: "PHOTO").compactMap { photo in
                guard let encoded = photo.findChild(name: "BINVAL")?.value else { return nil }
                return Data(base64Encoded: encoded.filter { !$0.isWhitespace })
            }
        case .v4:
            return root.getChildren(name: "photo").compactMap { photo in
                guard let uri = photo.findChild(name: "uri")?.value, uri.hasPrefix("data:"), let comma = uri.firstIndex(of: ",")
                else { return nil }
                return Data(base64Encoded: String(uri[uri.index(after: comma)...]).filter { !$0.isWhitespace })
            }
        }
    }

    // MARK: Writing

    /// Replaces the fields that differ from what the server holds and keeps everything else as it is.
    func publish(_ card: ContactCard) async throws {
        let current = try await fetch(from: nil)
        let root = Self.merged(card.trimmed, into: current)
        let iq = Iq()
        iq.type = .set
        iq.addChild(root)
        try await write(iq: iq, timeout: 20)
    }

    static func merged(_ card: ContactCard, into current: Fetched) -> Element {
        let root = Element(element: current.root)
        for mapping in current.format.mappings {
            let wanted = card[keyPath: mapping.field]
            guard wanted != current.card[keyPath: mapping.field] else { continue }
            let existing = root.findChild(name: mapping.element)
            if wanted.isEmpty {
                if let existing { root.removeChild(existing) }
                continue
            }
            let text = mapping.prefix + wanted
            let element = existing ?? Element(name: mapping.element)
            if let innerName = mapping.inner {
                if let inner = element.findChild(name: innerName) {
                    inner.value = text
                } else {
                    element.addChild(Element(name: innerName, cdata: text))
                }
            } else {
                element.value = text
            }
            if existing == nil { root.addChild(element) }
        }
        return root
    }
}
