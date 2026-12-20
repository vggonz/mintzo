import Foundation

/// Adjustments to an SDP offer before it goes out as Jingle.
public enum SDPOffer {
    /// Removes RTX (RFC 4588) from every video section: its payload types and the second SSRC, with its
    /// `ssrc-group:FID`, that carries the retransmissions. With RTX a video section has two SSRCs, and a peer that
    /// tells tracks apart by SSRC when it rebuilds the SDP from Jingle sees two tracks in one section and rejects the
    /// offer. Without it a section has one, and NACK still retransmits through the main one.
    ///
    /// A section that would be left without a payload type is kept as it was. Everything else, line endings included,
    /// stays as it is.
    public static func withoutRetransmission(_ sdp: String) -> String {
        // Split on scalars: "\r\n" is a single Character, so a Character-based split on "\n" would miss it.
        let lines = sdp.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String(String.UnicodeScalarView($0)) }
        var sectionStarts = lines.indices.filter { lines[$0].hasPrefix("m=") }
        guard !sectionStarts.isEmpty else { return sdp }
        sectionStarts.append(lines.count)

        var result = Array(lines[0..<sectionStarts[0]])
        for (position, start) in sectionStarts.dropLast().enumerated() {
            let section = Array(lines[start..<sectionStarts[position + 1]])
            result += section[0].hasPrefix("m=video ") ? strippingRetransmission(section) : section
        }
        return result.joined(separator: "\n")
    }

    private static func strippingRetransmission(_ section: [String]) -> [String] {
        var retransmissionTypes: Set<String> = []
        var retransmissionSources: Set<String> = []
        for raw in section {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("a=rtpmap:") {
                let parts = line.dropFirst("a=rtpmap:".count).split(separator: " ", maxSplits: 1)
                if parts.count == 2, parts[1].lowercased().hasPrefix("rtx/") { retransmissionTypes.insert(String(parts[0])) }
            } else if line.hasPrefix("a=ssrc-group:FID ") {
                let sources = line.dropFirst("a=ssrc-group:FID ".count).split(separator: " ")
                if sources.count >= 2 { sources.dropFirst().forEach { retransmissionSources.insert(String($0)) } }
            }
        }
        guard !retransmissionTypes.isEmpty || !retransmissionSources.isEmpty else { return section }

        let header = section[0].trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
        guard header.count > 3 else { return section }
        let kept = header.dropFirst(3).filter { !retransmissionTypes.contains($0) }
        guard !kept.isEmpty else { return section }
        let lineEnding = section[0].hasSuffix("\r") ? "\r" : ""

        var result = [(header.prefix(3) + kept).joined(separator: " ") + lineEnding]
        for raw in section.dropFirst() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let type = payloadType(of: line), retransmissionTypes.contains(type) { continue }
            if line.hasPrefix("a=ssrc-group:FID ") { continue }
            if line.hasPrefix("a=ssrc:"),
               let source = line.dropFirst("a=ssrc:".count).split(separator: " ").first,
               retransmissionSources.contains(String(source)) { continue }
            result.append(raw)
        }
        return result
    }

    /// The payload type an `a=rtpmap`, `a=fmtp` or `a=rtcp-fb` line is about.
    private static func payloadType(of line: String) -> String? {
        for prefix in ["a=rtpmap:", "a=fmtp:", "a=rtcp-fb:"] where line.hasPrefix(prefix) {
            return line.dropFirst(prefix.count).split(separator: " ").first.map(String.init)
        }
        return nil
    }
}
