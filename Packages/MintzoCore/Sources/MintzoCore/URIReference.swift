/// A URI split the way RFC 3986 (section 3 and appendix B) splits it:
/// `scheme ":" [ "//" authority ] path [ "?" query ] [ "#" fragment ]`.
///
/// It is the one reading every link goes through, whatever its scheme, and it is written on the Swift standard library
/// alone, so the same text reads the same way on every platform. It only splits: what the parts mean, which characters
/// they may hold and whether to act on them is up to the scheme (`XMPPLink`, `MailtoLink`). In `xmpp:room@host?join`
/// everything before the first `:` is the scheme and nothing else: there is no authority, so `xmpp:` can never be taken
/// for the user of a `scheme://user@host` address.
struct URIReference: Sendable, Equatable {
    /// Anything longer is not a link someone shared, and bounds the work done on a hostile one.
    static let maxLength = 2048

    /// In lower case.
    let scheme: String
    /// What follows `//`, up to the next `/`, `?` or `#`; nil when the link has no `//`.
    let authority: String?
    /// Starts with `/` after an authority; empty when there is nothing.
    let path: String
    let query: String?
    let fragment: String?

    init?(parsing text: String) {
        guard text.utf8.count <= Self.maxLength else { return nil }
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count, scalars[index] != ":", !Self.endsTheScheme(scalars[index]) { index += 1 }
        guard index > 0, index < scalars.count, scalars[index] == ":", Self.isScheme(scalars[..<index]) else { return nil }
        scheme = LinkText.string(scalars[..<index]).lowercased()
        index += 1

        if index + 1 < scalars.count, scalars[index] == "/", scalars[index + 1] == "/" {
            index += 2
            authority = Self.take(scalars, from: &index) { $0 == "/" || $0 == "?" || $0 == "#" }
        } else {
            authority = nil
        }
        path = Self.take(scalars, from: &index) { $0 == "?" || $0 == "#" }
        if index < scalars.count, scalars[index] == "?" {
            index += 1
            query = Self.take(scalars, from: &index) { $0 == "#" }
        } else {
            query = nil
        }
        if index < scalars.count, scalars[index] == "#" {
            fragment = LinkText.string(scalars[(index + 1)...])
        } else {
            fragment = nil
        }
    }

    private static func take(_ scalars: [Unicode.Scalar], from index: inout Int, until stop: (Unicode.Scalar) -> Bool) -> String {
        let start = index
        while index < scalars.count, !stop(scalars[index]) { index += 1 }
        return LinkText.string(scalars[start..<index])
    }

    private static func endsTheScheme(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "/" || scalar == "?" || scalar == "#"
    }

    /// ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )
    private static func isScheme(_ scalars: ArraySlice<Unicode.Scalar>) -> Bool {
        guard let first = scalars.first, LinkText.isASCIILetter(first) else { return false }
        return scalars.allSatisfy { LinkText.isASCIILetter($0) || LinkText.isASCIIDigit($0) || $0 == "+" || $0 == "-" || $0 == "." }
    }
}

/// Percent-encoding (RFC 3986 section 2.1) read on the bytes.
enum PercentEncoding {
    /// The text with every `%XX` replaced by the byte it stands for, read as UTF-8; nil when an escape is cut short or
    /// not hexadecimal, when the bytes are not UTF-8, or when one of them is NUL.
    static func decode(_ text: String) -> String? {
        var bytes: [UInt8] = []
        var iterator = text.utf8.makeIterator()
        while let byte = iterator.next() {
            guard byte == UInt8(ascii: "%") else {
                bytes.append(byte)
                continue
            }
            guard let high = iterator.next().flatMap(hexValue), let low = iterator.next().flatMap(hexValue) else { return nil }
            let decoded = high << 4 | low
            guard decoded != 0 else { return nil }
            bytes.append(decoded)
        }
        var source = bytes.makeIterator()
        var decoder = UTF8()
        var scalars = String.UnicodeScalarView()
        while true {
            switch decoder.decode(&source) {
            case .scalarValue(let scalar): scalars.append(scalar)
            case .emptyInput: return String(scalars)
            case .error: return nil
            }
        }
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
        default: return nil
        }
    }
}

/// What the readers of links ask of a character, answered from its Unicode properties and nothing else.
enum LinkText {
    static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        String(String.UnicodeScalarView(scalars))
    }

    static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z")
    }

    static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar >= "0" && scalar <= "9"
    }

    /// White space and line breaks, including the separators of Unicode category Z.
    static func isBlank(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isWhitespace { return true }
        switch scalar.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    /// Control characters and the invisible format characters (zero-width spaces and joiners, direction marks, the soft
    /// hyphen, byte-order marks).
    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format: return true
        default: return false
        }
    }

    /// A character the user of an address (the part before the `@`) cannot have.
    static func isForbiddenInUser(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\"", "&", "'", "/", ":", "<", ">", "@": return true
        default: return isBlank(scalar) || isInvisible(scalar)
        }
    }

    /// A character a domain may have: a letter, a mark or a number of any script, or `-`, `.` and `_`.
    static func isDomainCharacter(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "-" || scalar == "." || scalar == "_" { return true }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .nonspacingMark, .spacingMark, .enclosingMark,
            .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    /// The text without the blanks at either end.
    static func trimmed(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.firstIndex(where: { !isBlank($0) }), let last = scalars.lastIndex(where: { !isBlank($0) }) else {
            return ""
        }
        return string(scalars[first...last])
    }

    /// The text without its first scalar when that is `scalar`.
    static func droppingLeading(_ scalar: Unicode.Scalar, from text: String) -> String {
        var scalars = text.unicodeScalars
        if scalars.first == scalar { scalars.removeFirst() }
        return String(scalars)
    }

    /// The text without the run of `scalar` at its end.
    static func droppingTrailing(_ scalar: Unicode.Scalar, from text: String) -> String {
        var scalars = text.unicodeScalars
        while scalars.last == scalar { scalars.removeLast() }
        return String(scalars)
    }
}
