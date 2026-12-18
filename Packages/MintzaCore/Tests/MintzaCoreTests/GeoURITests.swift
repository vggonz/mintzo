import XCTest
@testable import MintzaCore

final class GeoURITests: XCTestCase {
    func testParsesAPositionWithAndWithoutUncertainty() {
        XCTAssertEqual(
            GeoURI.parse(body: "geo:40.416775,-3.703790"),
            GeoURI(latitude: 40.416775, longitude: -3.70379))
        XCTAssertEqual(
            GeoURI.parse(body: " GEO:48.2,16.3,183;crs=WGS84;u=12.5\n"),
            GeoURI(latitude: 48.2, longitude: 16.3, uncertainty: 12.5))
    }

    func testOnlyAWholeBodyThatIsAValidPositionCounts() {
        XCTAssertNil(GeoURI.parse(body: "meet me at geo:40.4,-3.7"))
        XCTAssertNil(GeoURI.parse(body: "geo:40.4,-3.7 is here"))
        XCTAssertNil(GeoURI.parse(body: "geo:91,0"))
        XCTAssertNil(GeoURI.parse(body: "geo:0,181"))
        XCTAssertNil(GeoURI.parse(body: "geo:nan,0"))
        XCTAssertNil(GeoURI.parse(body: "geo:40.4"))
        XCTAssertNil(GeoURI.parse(body: "geo:40.4,-3.7;crs=other"))
        XCTAssertNil(GeoURI.parse(body: "https://example.org/geo:40.4,-3.7"))
    }

    func testTheSentFormIsParsedBackAndNeverShowsNegativeZero() {
        let place = GeoURI(latitude: -33.8688, longitude: 151.2093, uncertainty: 8.04)
        XCTAssertEqual(place.uri, "geo:-33.868800,151.209300;u=8.0")
        XCTAssertEqual(GeoURI.parse(body: place.uri)?.latitude ?? 0, -33.8688, accuracy: 1e-9)
        XCTAssertEqual(GeoURI(latitude: -0.0000001, longitude: 0).uri, "geo:0.000000,0.000000")
    }
}
