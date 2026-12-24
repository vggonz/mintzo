/// Takes what identifies people and servers out of free-form diagnostic text before it leaves the device.
///
/// Addresses (JIDs and e-mail addresses), host names, IP addresses and URLs become placeholders: `<jid-1>`, `<host-1>`,
/// `<ip-1>` and `<url-1>`, and the resource of a full address becomes `<res-1>` (`alice@example.org/phone` turns into
/// `<jid-1>/<res-1>`). Inside one call the same text always gets the same placeholder and different texts get different
/// ones, so the shape of the log stays readable. Words, numbers, ports, times, versions and error names are kept.
/// A token that might be a host is redacted rather than kept.
public enum LogRedactor {
    public static func redact(_ text: String) -> String {
        var redactor = Redactor()
        return redactor.redact(text)
    }
}

private struct Redactor {
    private enum Kind: String, Hashable {
        case jid, host, ip, url
        case resource = "res"
    }

    private enum Part {
        case plain([Character])
        case url(scheme: String, rest: String)
    }

    private var numbers: [Kind: [String: Int]] = [:]

    mutating func redact(_ text: String) -> String {
        var result = ""
        for part in Self.splitURLs(Array(text)) {
            switch part {
            case .plain(let characters): result += redactPlain(characters)
            case .url(let scheme, let rest): result += scheme + placeholder(.url, rest)
            }
        }
        return result
    }

    private mutating func placeholder(_ kind: Kind, _ original: String) -> String {
        var known = numbers[kind, default: [:]]
        let number: Int
        if let existing = known[original] {
            number = existing
        } else {
            number = known.count + 1
            known[original] = number
            numbers[kind] = known
        }
        return "<\(kind.rawValue)-\(number)>"
    }

    // MARK: URLs

    /// Schemes that have no `//` after the colon.
    private static let bareSchemes: Set<String> = ["xmpp", "mailto", "geo", "tel", "sms", "sip", "sips"]
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "'", "\""]

    private static let closers: [Character: Character] = [")": "(", "]": "[", "}": "{"]

    /// A closing bracket belongs to the URL when it closes one opened inside it.
    private static func hasBalancedPairs(_ body: ArraySlice<Character>, _ open: Character, _ close: Character) -> Bool {
        body.filter { $0 == open }.count >= body.filter { $0 == close }.count
    }

    private static func splitURLs(_ chars: [Character]) -> [Part] {
        var parts: [Part] = []
        var plainStart = 0
        var i = 0
        while i < chars.count {
            let startsWord = i == 0 || !(chars[i - 1].isLetter || chars[i - 1].isNumber)
            if startsWord, chars[i].isASCII, chars[i].isLetter, let match = urlMatch(chars, at: i) {
                if plainStart < i { parts.append(.plain(Array(chars[plainStart..<i]))) }
                parts.append(.url(scheme: match.scheme, rest: match.rest))
                i = match.end
                plainStart = i
            } else {
                i += 1
            }
        }
        if plainStart < chars.count { parts.append(.plain(Array(chars[plainStart...]))) }
        return parts
    }

    private static func urlMatch(_ chars: [Character], at start: Int) -> (end: Int, scheme: String, rest: String)? {
        var colon = start
        while colon < chars.count, colon - start < 24, chars[colon].isASCII,
            chars[colon].isLetter || chars[colon].isNumber || "+-.".contains(chars[colon])
        {
            colon += 1
        }
        guard colon < chars.count, chars[colon] == ":" else { return nil }
        var bodyStart = colon + 1
        if bodyStart + 1 < chars.count, chars[bodyStart] == "/", chars[bodyStart + 1] == "/" {
            bodyStart += 2
        } else if !bareSchemes.contains(String(chars[start..<colon]).lowercased()) {
            return nil
        }
        var end = bodyStart
        while end < chars.count, !(chars[end].isWhitespace || "<>\"`".contains(chars[end])) { end += 1 }
        while end > bodyStart, trailingPunctuation.contains(chars[end - 1]) {
            if let opener = closers[chars[end - 1]], hasBalancedPairs(chars[bodyStart..<end], opener, chars[end - 1]) { break }
            end -= 1
        }
        guard end > bodyStart else { return nil }
        return (end, String(chars[start..<bodyStart]), String(chars[bodyStart..<end]))
    }

    // MARK: Everything else

    private mutating func redactPlain(_ chars: [Character]) -> String {
        var result = ""
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "<", let end = Self.placeholderEnd(chars, at: i) {
                result += String(chars[i..<end])
                i = end
            } else if c == "[", let literal = bracketedIPv6(chars, at: i) {
                result += literal.text
                i = literal.end
            } else if Self.isTokenCharacter(c) {
                var end = i + 1
                while end < chars.count, Self.isTokenCharacter(chars[end]) { end += 1 }
                result += redactToken(String(chars[i..<end]))
                i = end
            } else {
                result.append(c)
                i += 1
            }
        }
        return result
    }

    private static func isTokenCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || ".-_@/:%+~".contains(c) || (!c.isASCII && !c.isWhitespace && !c.isPunctuation)
    }

    /// A placeholder from an earlier pass is left alone, so redacting twice changes nothing.
    private static func placeholderEnd(_ chars: [Character], at start: Int) -> Int? {
        var end = start + 1
        while end < chars.count, end - start <= 12, chars[end] != ">" { end += 1 }
        guard end < chars.count, chars[end] == ">" else { return nil }
        let name = chars[(start + 1)..<end].split(separator: "-", omittingEmptySubsequences: false).map { String($0) }
        guard name.count == 2, ["jid", "host", "ip", "url", "res"].contains(name[0]),
            !name[1].isEmpty, name[1].allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }
        return end + 1
    }

    private mutating func bracketedIPv6(_ chars: [Character], at start: Int) -> (text: String, end: Int)? {
        var close = start + 1
        while close < chars.count, close - start <= 64, Self.isTokenCharacter(chars[close]) { close += 1 }
        guard close < chars.count, chars[close] == "]", close > start + 1 else { return nil }
        let inner = String(chars[(start + 1)..<close])
        guard Self.isIPv6(Substring(inner)) else { return nil }
        return ("[" + placeholder(.ip, inner.lowercased()) + "]", close + 1)
    }

    private mutating func redactToken(_ token: String) -> String {
        var core = Substring(token)
        var trailing = ""

        // A full IPv6 address may end in colons; a full stop after it is punctuation.
        var withoutDots = core
        while withoutDots.last == "." { withoutDots.removeLast() }
        if Self.isIPv6(withoutDots) {
            return placeholder(.ip, withoutDots.lowercased()) + String(core.dropFirst(withoutDots.count))
        }

        while let last = core.last, last == "." || last == ":" {
            trailing.insert(last, at: trailing.startIndex)
            core.removeLast()
        }
        var leading = ""
        while let first = core.first, first == "." {
            leading.append(first)
            core.removeFirst()
        }
        guard !core.isEmpty else { return token }
        return leading + redactPath(core) + trailing
    }

    /// `a@b.org/resource`, `b.org/path`, or a path whose parts are looked at one by one.
    private mutating func redactPath(_ text: Substring) -> String {
        guard let slash = text.firstIndex(of: "/") else { return redactColonSeparated(text) }
        let head = text[..<slash]
        let tail = text[text.index(after: slash)...]
        if !head.isEmpty {
            if Self.isIPv6(head) { return placeholder(.ip, head.lowercased()) + "/" + String(tail) }
            if let name = address(or: head) {
                return tail.isEmpty ? name + "/" : name + "/" + placeholder(.resource, String(tail))
            }
        }
        return text.split(separator: "/", omittingEmptySubsequences: false)
            .map { redactColonSeparated($0) }
            .joined(separator: "/")
    }

    /// A JID or a host name, with an optional port after it.
    private mutating func address(or head: Substring) -> String? {
        var name = head
        var port = ""
        if let colon = name.lastIndex(of: ":") {
            let digits = name[name.index(after: colon)...]
            if (1...5).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) {
                port = String(name[colon...])
                name = name[..<colon]
            }
        }
        if name.contains("@") { return jid(name).map { $0 + port } }
        guard Self.isHostName(name) else { return nil }
        return placeholder(.host, name.lowercased()) + port
    }

    private mutating func jid(_ text: Substring) -> String? {
        guard let at = text.firstIndex(of: "@"), at != text.startIndex, text.index(after: at) != text.endIndex else { return nil }
        return placeholder(.jid, text.lowercased())
    }

    private mutating func redactColonSeparated(_ text: Substring) -> String {
        text.split(separator: ":", omittingEmptySubsequences: false)
            .map { redactAtom($0) }
            .joined(separator: ":")
    }

    private mutating func redactAtom(_ text: Substring) -> String {
        if text.isEmpty { return "" }
        if Self.isIPv4(text) { return placeholder(.ip, String(text)) }
        if text.contains("@") { return jid(text) ?? String(text) }
        if Self.isHostName(text) { return placeholder(.host, text.lowercased()) }
        return String(text)
    }

    // MARK: Recognizing addresses

    /// Extensions that make `name.ext` a file name; none of them is a top-level domain.
    private static let fileExtensions: Set<String> = [
        "txt", "log", "json", "png", "jpg", "jpeg", "gif", "heic", "pdf", "sqlite", "plist", "xml", "csv", "html", "wav", "caf",
    ]

    private static func isIPv4(_ text: Substring) -> Bool {
        let groups = text.split(separator: ".", omittingEmptySubsequences: false)
        return groups.count == 4 && groups.allSatisfy { (1...3).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    /// Dotted labels ending in something that can be a top-level domain. Version numbers, times, numbers with decimals
    /// and `Type.member` or `error_name` identifiers do not qualify.
    private static func isHostName(_ text: Substring) -> Bool {
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy(isHostLabel), let last = labels.last, isTopLevelLabel(last) else { return false }
        if labels.count == 2 {
            if fileExtensions.contains(last.lowercased()) { return false }
            if hasCamelCase(labels[0]) { return false }
        }
        return true
    }

    private static func isHostLabel(_ label: Substring) -> Bool {
        guard let first = label.first, let last = label.last, first != "-", last != "-" else { return false }
        // A leading underscore is what service records use (`_xmpp-client._tcp`).
        let body = first == "_" ? label.dropFirst() : label
        return !body.isEmpty && body.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    private static func isTopLevelLabel(_ label: Substring) -> Bool {
        let lower = label.lowercased()
        if lower.hasPrefix("xn--") { return true }
        guard (2...24).contains(label.count), label.allSatisfy(\.isLetter) else { return false }
        // `org`, `ORG` and `Org` are domains; `DatabaseError` and `URLSession` are code.
        return label.lowercased() == String(label) || label.uppercased() == String(label) || label.dropFirst() == lower.dropFirst()
    }

    private static func hasCamelCase(_ label: Substring) -> Bool {
        var previous: Character?
        for c in label {
            if let previous, previous.isLowercase, c.isUppercase { return true }
            previous = c
        }
        return false
    }

    private static func isHexDigit(_ c: Character) -> Bool { c.isASCII && c.isHexDigit }

    /// RFC 4291 text forms, with an optional zone (`%en0`) and an embedded IPv4 tail. Times such as `12:30:45` are not
    /// addresses: they have neither eight groups nor a `::`.
    private static func isIPv6(_ text: Substring) -> Bool {
        var body = text
        if let percent = body.firstIndex(of: "%") {
            let zone = body[body.index(after: percent)...]
            guard !zone.isEmpty, zone.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") })
            else { return false }
            body = body[..<percent]
        }
        guard body.contains(":"), body.contains(where: isHexDigit), body.allSatisfy({ $0 == ":" || $0 == "." || isHexDigit($0) })
        else { return false }

        let chars = Array(body)
        var compressed: Int?
        var i = 0
        while i + 1 < chars.count {
            guard chars[i] == ":", chars[i + 1] == ":" else {
                i += 1
                continue
            }
            if compressed != nil || (i + 2 < chars.count && chars[i + 2] == ":") { return false }
            compressed = i
            i += 2
        }

        let sides: [[Character]]
        if let compressed {
            sides = [Array(chars[..<compressed]), Array(chars[(compressed + 2)...])]
        } else {
            sides = [chars]
        }
        var groupCount = 0
        for (index, side) in sides.enumerated() where !side.isEmpty {
            let groups = side.split(separator: ":", omittingEmptySubsequences: false)
            for (position, group) in groups.enumerated() {
                let isLastOfAddress = index == sides.count - 1 && position == groups.count - 1
                if isLastOfAddress, group.contains(".") {
                    guard isIPv4(Substring(String(group))) else { return false }
                    groupCount += 2
                } else {
                    guard (1...4).contains(group.count), group.allSatisfy(isHexDigit) else { return false }
                    groupCount += 1
                }
            }
        }
        return compressed == nil ? groupCount == 8 : groupCount <= 7
    }
}
