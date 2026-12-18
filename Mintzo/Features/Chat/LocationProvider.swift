import CoreLocation
import Foundation
import MintzoCore

enum LocationError: Error {
    case denied
    case unavailable
}

/// A one-off position fix for sharing in a chat. The system asks for permission the first time.
enum LocationProvider {
    private static let timeout: Duration = .seconds(20)
    /// A fix this close (in metres) is good enough to share.
    private static let acceptableAccuracy: CLLocationAccuracy = 100

    static func current() async throws -> GeoURI {
        try await withThrowingTaskGroup(of: GeoURI.self) { group in
            group.addTask { try await fix() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw LocationError.unavailable
            }
            defer { group.cancelAll() }
            guard let place = try await group.next() else { throw LocationError.unavailable }
            return place
        }
    }

    private static func fix() async throws -> GeoURI {
        for try await update in CLLocationUpdate.liveUpdates() {
            if update.authorizationDenied || update.authorizationDeniedGlobally { throw LocationError.denied }
            guard let location = update.location,
                  location.horizontalAccuracy >= 0, location.horizontalAccuracy <= acceptableAccuracy
            else { continue }
            return GeoURI(
                latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                uncertainty: location.horizontalAccuracy)
        }
        throw LocationError.unavailable
    }
}
