import Foundation

/// Sections of one bundle share a single transport, and some SDP writers state it only on the first section.
/// Jingle describes the transport inside every content, so the sections that leave it out are completed here.
public enum SDPBundleTransport {
    private static let attributes = ["a=ice-ufrag:", "a=ice-pwd:", "a=fingerprint:", "a=setup:"]

    /// The same SDP, with each media section of a bundle given the transport attributes it lacks.
    /// An SDP without a BUNDLE group is returned unchanged.
    public static func inheritingTransport(_ sdp: String) -> String {
        guard sdp.utf8.count <= 64 * 1024 else { return sdp }
        var lines = sdp.components(separatedBy: "\r\n")
        guard lines.contains(where: { $0.hasPrefix("a=group:BUNDLE ") }),
              let firstMedia = lines.firstIndex(where: { $0.hasPrefix("m=") }) else { return sdp }

        var starts = lines.indices.filter { lines[$0].hasPrefix("m=") }
        starts.append(lines.endIndex)
        // The text after the final CRLF is an empty element that belongs to no section.
        let end = lines.last == "" ? lines.count - 1 : lines.count
        starts[starts.count - 1] = end

        var donors: [String: String] = [:]
        for line in lines[..<firstMedia] {
            for prefix in attributes where donors[prefix] == nil && line.hasPrefix(prefix) { donors[prefix] = line }
        }
        for (index, start) in starts.dropLast().enumerated() {
            for line in lines[start..<starts[index + 1]] {
                for prefix in attributes where donors[prefix] == nil && line.hasPrefix(prefix) { donors[prefix] = line }
            }
        }

        // Work backwards so earlier insertion points stay valid.
        for (index, start) in starts.dropLast().enumerated().reversed() {
            let sectionEnd = starts[index + 1]
            let present = lines[start..<sectionEnd]
            let missing = attributes.compactMap { prefix -> String? in
                present.contains(where: { $0.hasPrefix(prefix) }) ? nil : donors[prefix]
            }
            lines.insert(contentsOf: missing, at: sectionEnd)
        }
        return lines.joined(separator: "\r\n")
    }
}
