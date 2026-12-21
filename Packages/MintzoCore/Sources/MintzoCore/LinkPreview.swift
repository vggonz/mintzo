import Foundation

/// What a link preview shows about a page.
public struct LinkMetadata: Sendable, Equatable {
    public var title: String?
    public var summary: String?
    public var siteName: String?
    public var imageURL: URL?

    public init(title: String? = nil, summary: String? = nil, siteName: String? = nil, imageURL: URL? = nil) {
        self.title = title
        self.summary = summary
        self.siteName = siteName
        self.imageURL = imageURL
    }

    /// A card with no words has nothing to say about the page.
    public var isEmpty: Bool { title == nil && summary == nil }
}

/// Which links may be previewed and how much a preview may cost. Fetching a preview makes the device contact the
/// site a message points to, so only plain public web addresses qualify, and every download is bounded.
public enum LinkPreviewPolicy {
    public static let maxHTMLBytes = 512 * 1024
    public static let maxImageBytes = 2 * 1024 * 1024
    public static let maxRedirects = 3
    /// The picture kept with a preview: its longest side and its size once compressed.
    public static let storedImageMaxPixel = 480
    public static let storedImageMaxBytes = 100 * 1024

    /// The address a message gets a preview for: its first link, when that is safe to contact. Quoted text does not
    /// count, since the link was not part of what the sender wrote.
    public static func eligibleURL(in body: String) -> URL? {
        guard let link = MessageText.links(in: MessageText.withoutQuotes(body)).first(where: \.isWeb) else { return nil }
        return isSafeToFetch(link.url) ? link.url : nil
    }

    /// Only `https`, on the standard port, without credentials, towards a public-looking host name.
    public static func isSafeToFetch(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
            url.port == nil || url.port == 443, let host = url.host
        else { return false }
        return isSafeHost(host)
    }

    private static let reservedSuffixes: Set<String> = [
        "local", "localhost", "internal", "lan", "home", "corp", "intranet", "private", "localdomain", "arpa", "onion",
    ]

    /// A host name that looks like something on the public internet. Addresses written out as numbers, names without
    /// a dot and the suffixes used inside private networks are refused; so is anything that is not plain ASCII.
    /// A public name may still point to a private address; the fetcher checks where a name leads before connecting.
    public static func isSafeHost(_ host: String) -> Bool {
        var name = host.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        guard !name.isEmpty, name.utf8.count <= 253 else { return false }
        let allowed = name.utf8.allSatisfy {
            ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x2E || $0 == 0x5F
        }
        guard allowed else { return false }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 63 }), let last = labels.last
        else { return false }
        // Numeric forms ("127.1", "0x7f.1") have no letters in the last label, or start like a hex number.
        guard last.utf8.contains(where: { $0 >= 0x61 && $0 <= 0x7A }), !last.hasPrefix("0x") else { return false }
        return !reservedSuffixes.contains(String(last))
    }

    /// Whether a resolved address (4 bytes for IPv4, 16 for IPv6) belongs to the public internet.
    public static func isPublicAddress(_ bytes: [UInt8]) -> Bool {
        switch bytes.count {
        case 4: return isPublicIPv4(bytes)
        case 16: return isPublicIPv6(bytes)
        default: return false
        }
    }

    private static func isPublicIPv4(_ b: [UInt8]) -> Bool {
        switch (b[0], b[1], b[2]) {
        case (0, _, _), (10, _, _), (127, _, _): return false
        case (100, 64...127, _): return false
        case (169, 254, _): return false
        case (172, 16...31, _): return false
        case (192, 0, 0), (192, 0, 2), (192, 88, 99), (192, 168, _): return false
        case (198, 18...19, _), (198, 51, 100), (203, 0, 113): return false
        case (224..., _, _): return false
        default: return true
        }
    }

    private static func isPublicIPv6(_ b: [UInt8]) -> Bool {
        let prefix = b[0..<10]
        // IPv4-mapped (::ffff:a.b.c.d) and NAT64 (64:ff9b::/96) carry an IPv4 address that decides.
        if prefix.allSatisfy({ $0 == 0 }), b[10] == 0xFF, b[11] == 0xFF { return isPublicIPv4(Array(b[12..<16])) }
        if b[0] == 0x00, b[1] == 0x64, b[2] == 0xFF, b[3] == 0x9B, b[4..<12].allSatisfy({ $0 == 0 }) {
            return isPublicIPv4(Array(b[12..<16]))
        }
        // Only global unicast (2000::/3) is public, less the documentation range; 6to4 wraps an IPv4 address.
        guard b[0] & 0xE0 == 0x20 else { return false }
        if b[0] == 0x20, b[1] == 0x01, b[2] == 0x0D, b[3] == 0xB8 { return false }
        if b[0] == 0x20, b[1] == 0x02 { return isPublicIPv4(Array(b[2..<6])) }
        return true
    }
}

/// Reads the few things a preview shows from the start of a page: the Open Graph and Twitter card tags, the
/// description and the title. Nothing in the page is executed or followed (scripts, styles and refresh tags are
/// skipped), only the first `LinkPreviewPolicy.maxHTMLBytes` are read and every value is bounded and cleaned.
public enum LinkMetadataParser {
    public static let maxTitleLength = 200
    public static let maxSummaryLength = 300
    public static let maxSiteNameLength = 80

    /// `charset` is what the server declared; the page is read as UTF-8 unless it says it is Latin-1.
    public static func parse(html: Data, charset: String? = nil, baseURL: URL) -> LinkMetadata {
        let bytes = Array(html.prefix(LinkPreviewPolicy.maxHTMLBytes))
        let isLatin1 = ["iso-8859-1", "latin1", "windows-1252", "us-ascii"].contains(charset?.lowercased() ?? "")
        func text(_ range: Range<Int>) -> String {
            isLatin1
                ? String(bytes[range].map { Character(Unicode.Scalar($0)) })
                : String(decoding: bytes[range], as: UTF8.self)
        }

        var metas: [String: String] = [:]
        var pageTitle: String?
        var index = 0
        scan: while index < bytes.count {
            guard let open = bytes[index...].firstIndex(of: UInt8(ascii: "<")) else { break }
            index = open + 1
            guard index < bytes.count else { break }
            if matches("!--", in: bytes, at: index) {
                index = find("-->", in: bytes, from: index + 3).map { $0 + 3 } ?? bytes.count
                continue
            }
            if bytes[index] == UInt8(ascii: "!") || bytes[index] == UInt8(ascii: "?") {
                index = bytes[index...].firstIndex(of: UInt8(ascii: ">")).map { $0 + 1 } ?? bytes.count
                continue
            }
            let isClosing = bytes[index] == UInt8(ascii: "/")
            if isClosing { index += 1 }
            let nameStart = index
            while index < bytes.count, isNameByte(bytes[index]) { index += 1 }
            let name = String(decoding: bytes[nameStart..<index].map(lowercase), as: UTF8.self)
            if isClosing {
                if name == "head" { break scan }
                continue
            }
            switch name {
            case "body":
                break scan
            case "meta":
                let attributes = readAttributes(bytes, &index, text: text)
                if let key = (attributes["property"] ?? attributes["name"])?.lowercased(),
                    let content = attributes["content"], metas[key] == nil
                {
                    metas[key] = content
                }
            case "title":
                _ = readAttributes(bytes, &index, text: text)
                if pageTitle == nil {
                    let end = bytes[index...].prefix(2048).firstIndex(of: UInt8(ascii: "<")) ?? min(index + 2048, bytes.count)
                    pageTitle = text(index..<end)
                    index = end
                }
            case "script", "style", "noscript", "template":
                _ = readAttributes(bytes, &index, text: text)
                index = find("</\(name)", in: bytes, from: index) ?? bytes.count
            default:
                _ = readAttributes(bytes, &index, text: text)
            }
        }

        func first(_ keys: String...) -> String? { keys.lazy.compactMap { metas[$0] }.first }
        return LinkMetadata(
            title: clean(first("og:title", "twitter:title") ?? pageTitle, limit: maxTitleLength),
            summary: clean(
                first("og:description", "twitter:description", "description"), limit: maxSummaryLength),
            siteName: clean(first("og:site_name"), limit: maxSiteNameLength),
            imageURL: imageURL(
                first("og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src"),
                base: baseURL))
    }

    // MARK: Values

    /// The picture's address against the page's, on https and passing the same checks as the page itself.
    static func imageURL(_ raw: String?, base: URL) -> URL? {
        guard let raw = raw.map({ decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) }), !raw.isEmpty,
            raw.utf8.count <= 2048, let resolved = URL(string: raw, relativeTo: base)?.absoluteURL,
            var components = URLComponents(url: resolved, resolvingAgainstBaseURL: true)
        else { return nil }
        if components.scheme?.lowercased() == "http" { components.scheme = "https" }
        guard let url = components.url, LinkPreviewPolicy.isSafeToFetch(url) else { return nil }
        return url
    }

    /// Plain, single-line text of a bounded length: entities decoded, controls and direction overrides dropped,
    /// whitespace collapsed.
    static func clean(_ raw: String?, limit: Int) -> String? {
        guard let raw else { return nil }
        var scalars = String.UnicodeScalarView()
        for scalar in decodeEntities(raw).unicodeScalars where !PeerName.isDirectionControl(scalar) {
            if scalar.properties.generalCategory == .control || scalar.properties.isWhitespace {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        let words = String(scalars).split(separator: " ", omittingEmptySubsequences: true)
        let text = words.joined(separator: " ")
        guard !text.isEmpty else { return nil }
        return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—",
        "hellip": "…", "laquo": "«", "raquo": "»", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™", "euro": "€", "pound": "£",
    ]

    /// Replaces the character references HTML pages commonly use; anything it does not know stays as written.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character == "&",
                let end = text[index...].prefix(12).firstIndex(of: ";"),
                let replacement = entity(String(text[text.index(after: index)..<end]))
            else {
                result.append(character)
                index = text.index(after: index)
                continue
            }
            result += replacement
            index = text.index(after: end)
        }
        return result
    }

    private static func entity(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let isHex = digits.first == "x" || digits.first == "X"
            guard let value = UInt32(isHex ? digits.dropFirst() : digits, radix: isHex ? 16 : 10), value != 0,
                let scalar = Unicode.Scalar(value)
            else { return nil }
            return String(Character(scalar))
        }
        return namedEntities[name]
    }

    // MARK: Scanning

    private static func isNameByte(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39)
            || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ":")
    }

    private static func lowercase(_ byte: UInt8) -> UInt8 {
        byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte
    }

    private static func matches(_ needle: String, in bytes: [UInt8], at index: Int) -> Bool {
        let needle = Array(needle.utf8)
        guard index + needle.count <= bytes.count else { return false }
        for offset in needle.indices where lowercase(bytes[index + offset]) != lowercase(needle[offset]) { return false }
        return true
    }

    /// Where `needle` next occurs, ignoring ASCII case.
    private static func find(_ needle: String, in bytes: [UInt8], from start: Int) -> Int? {
        let first = lowercase(needle.utf8.first ?? 0)
        var index = start
        while index < bytes.count {
            if lowercase(bytes[index]) == first, matches(needle, in: bytes, at: index) { return index }
            index += 1
        }
        return nil
    }

    private static let maxAttributes = 32
    private static let maxAttributeBytes = 4096

    /// Reads the attributes of a tag whose name has just been read, leaving `index` after its closing `>`.
    private static func readAttributes(_ bytes: [UInt8], _ index: inout Int, text: (Range<Int>) -> String) -> [String: String] {
        var attributes: [String: String] = [:]
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C }
        while index < bytes.count {
            while index < bytes.count, isSpace(bytes[index]) || bytes[index] == UInt8(ascii: "/") { index += 1 }
            guard index < bytes.count else { break }
            if bytes[index] == UInt8(ascii: ">") {
                index += 1
                return attributes
            }
            let nameStart = index
            while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: "="), bytes[index] != UInt8(ascii: ">"),
                bytes[index] != UInt8(ascii: "/")
            {
                index += 1
            }
            let name = String(decoding: bytes[nameStart..<index].map(lowercase), as: UTF8.self)
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
            var value = ""
            if index < bytes.count, bytes[index] == UInt8(ascii: "=") {
                index += 1
                while index < bytes.count, isSpace(bytes[index]) { index += 1 }
                if index < bytes.count, bytes[index] == UInt8(ascii: "\"") || bytes[index] == UInt8(ascii: "'") {
                    let quote = bytes[index]
                    let start = index + 1
                    guard let end = bytes[start...].firstIndex(of: quote) else {
                        index = bytes.count
                        return attributes
                    }
                    value = text(start..<min(end, start + maxAttributeBytes))
                    index = end + 1
                } else {
                    let start = index
                    while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: ">") { index += 1 }
                    value = text(start..<min(index, start + maxAttributeBytes))
                }
            }
            if !name.isEmpty, attributes.count < maxAttributes, attributes[name] == nil { attributes[name] = value }
        }
        return attributes
    }
}
