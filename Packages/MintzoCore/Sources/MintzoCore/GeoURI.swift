import Foundation

/// A place on Earth in the `geo:` URI form (RFC 5870) that Conversations, Dino and Gajim send as the whole body of a
/// message to share a location.
public struct GeoURI: Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double
    /// How far off the position may be, in metres (the `u` parameter).
    public let uncertainty: Double?

    public init(latitude: Double, longitude: Double, uncertainty: Double? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.uncertainty = uncertainty
    }

    /// The URI to send, with about a decimetre of precision.
    public var uri: String {
        var text = "geo:\(Self.format(latitude)),\(Self.format(longitude))"
        if let uncertainty { text += ";u=\(Self.format(uncertainty, digits: 1))" }
        return text
    }

    /// Reads a message body that is nothing but a `geo:` URI. Text around it, other schemes, positions outside
    /// the globe and coordinate systems other than WGS-84 give `nil`.
    public static func parse(body: String) -> GeoURI? {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 200, !text.contains(where: \.isWhitespace) else { return nil }
        guard text.lowercased().hasPrefix("geo:") else { return nil }
        let parts = text.dropFirst(4).split(separator: ";", omittingEmptySubsequences: false)
        guard let place = parts.first else { return nil }
        let numbers = place.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
        guard numbers.count == 2 || numbers.count == 3,
              let latitude = numbers[0], let longitude = numbers[1],
              numbers.allSatisfy({ $0?.isFinite == true }),
              (-90...90).contains(latitude), (-180...180).contains(longitude)
        else { return nil }

        var uncertainty: Double?
        for parameter in parts.dropFirst() {
            let pair = parameter.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            switch pair[0].lowercased() {
            case "crs" where pair[1].lowercased() != "wgs84":
                return nil
            case "u":
                if let value = Double(pair[1]), value.isFinite, value >= 0 { uncertainty = value }
            default:
                break
            }
        }
        return GeoURI(latitude: latitude, longitude: longitude, uncertainty: uncertainty)
    }

    private static func format(_ value: Double, digits: Int = 6) -> String {
        var text = String(format: "%.\(digits)f", value)
        if text.hasPrefix("-"), Double(text) == 0 { text.removeFirst() }
        return text
    }
}
