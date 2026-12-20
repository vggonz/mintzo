import Foundation

/// A short, content-free description of an SDP offer or answer for the connection log: which media sections it has,
/// which codecs each one lists and whether they are bundled. Addresses, credentials and fingerprints never appear.
public enum SDPSummary {
    /// The longest summary returned, whatever the SDP looks like.
    static let maxLength = 240
    private static let maxCodecsPerSection = 10

    /// For example `audio[opus telephone-event] video[VP8 rtx H264] bundle(0 1)`.
    public static func describe(_ sdp: String) -> String {
        var sections: [(kind: String, port: String, payloads: [String], codecs: [String: String], bundleOnly: Bool)] = []
        var bundle: [String] = []
        for rawLine in sdp.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("m=") {
                let parts = line.dropFirst(2).split(separator: " ")
                guard parts.count >= 4 else { continue }
                sections.append((String(parts[0]), String(parts[1]), parts.dropFirst(3).map(String.init), [:], false))
            } else if line.hasPrefix("a=rtpmap:"), !sections.isEmpty {
                let value = line.dropFirst("a=rtpmap:".count).split(separator: " ", maxSplits: 1)
                guard value.count == 2 else { continue }
                let name = value[1].split(separator: "/").first.map(String.init) ?? ""
                sections[sections.count - 1].codecs[String(value[0])] = name
            } else if line == "a=bundle-only", !sections.isEmpty {
                sections[sections.count - 1].bundleOnly = true
            } else if line.hasPrefix("a=group:BUNDLE") {
                bundle = line.dropFirst("a=group:BUNDLE".count).split(separator: " ").map(String.init)
            }
        }
        var parts = sections.map { section -> String in
            var names: [String] = []
            for payload in section.payloads {
                guard let name = section.codecs[payload], !names.contains(name) else { continue }
                names.append(name)
            }
            let shown = names.prefix(maxCodecsPerSection).map { sanitized($0) }.joined(separator: " ")
            let rejected = section.port == "0" && !section.bundleOnly ? " rejected" : ""
            return "\(sanitized(section.kind))[\(shown)]\(rejected)"
        }
        if !bundle.isEmpty { parts.append("bundle(\(bundle.prefix(8).map { sanitized($0) }.joined(separator: " ")))") }
        if parts.isEmpty { return "no media sections" }
        return String(parts.joined(separator: " ").prefix(maxLength))
    }

    /// How many media sections the SDP has that are in use: not rejected (port 0), unless they only ride on a bundle.
    public static func activeMediaSections(in sdp: String) -> Int {
        var count = 0
        var pending = false
        for rawLine in sdp.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("m=") {
                if pending { count += 1 }
                let parts = line.dropFirst(2).split(separator: " ")
                pending = parts.count >= 4 && parts[1] != "0"
                continue
            }
            if line == "a=bundle-only" { pending = true }
        }
        return pending ? count + 1 : count
    }

    /// Names and kinds come from the other side; only plain tokens go to the log.
    private static func sanitized(_ text: String) -> String {
        String(text.prefix(24).unicodeScalars.filter { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "-" || $0 == "_" || $0 == ".") })
    }
}
