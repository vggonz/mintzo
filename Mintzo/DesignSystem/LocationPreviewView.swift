import MapKit
import MintzoCore
import SwiftUI

/// A map showing a shared position; tapping it opens the place in Apple Maps.
struct LocationPreviewView: View {
    let place: GeoURI
    var size = CGSize(width: 230, height: 150)

    private var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
    }

    private var mapsURL: URL? {
        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", place.latitude, place.longitude))]
        return components?.url
    }

    var body: some View {
        let region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 500, longitudinalMeters: 500)
        let map = Map(initialPosition: .region(region), interactionModes: []) {
            Marker(String(localized: "Location"), coordinate: coordinate)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        if let mapsURL {
            Link(destination: mapsURL) { map }
                .accessibilityLabel(Text("Location"))
                .accessibilityHint(Text("Opens in Maps"))
        } else {
            map
        }
    }
}

/// Shows the position about to be shared so the user can confirm it.
struct LocationShareSheet: View {
    let place: GeoURI
    let onSend: () -> Void
    let onCancel: () -> Void

    /// A length in the unit the reader's region uses (feet and miles instead of metres, for instance).
    private static func distanceText(meters: Double) -> String {
        let formatter = MeasurementFormatter()
        formatter.unitOptions = .naturalScale
        formatter.unitStyle = .medium
        formatter.numberFormatter.maximumFractionDigits = 0
        return formatter.string(from: Measurement(value: meters, unit: UnitLength.meters))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                LocationPreviewView(place: place, size: CGSize(width: 320, height: 240))
                if let uncertainty = place.uncertainty {
                    Text("Accurate to about \(Self.distanceText(meters: uncertainty))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text("Everyone in this chat will see where you are right now.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button(action: onSend) {
                    Text("Send location").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.brandFill)
                .controlSize(.large)
            }
            .padding()
            .navigationTitle("Share location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
    }
}
