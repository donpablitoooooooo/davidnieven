import XCTest
@testable import SkiLike

final class PisteServiceTests: XCTestCase {

    /// Risposta Overpass con `out geom;`: una pista rossa, una seggiovia, una teleferica merci da ignorare.
    private let sample = """
    {
      "version": 0.6,
      "elements": [
        { "type": "way", "id": 101,
          "tags": { "piste:type": "downhill", "piste:difficulty": "intermediate", "piste:name": "Gran Risa" },
          "geometry": [ { "lat": 46.53, "lon": 11.88 }, { "lat": 46.52, "lon": 11.89 } ] },
        { "type": "way", "id": 202,
          "tags": { "aerialway": "chair_lift", "name": "Seggiovia Piz Sorega" },
          "geometry": [ { "lat": 46.51, "lon": 11.90 }, { "lat": 46.53, "lon": 11.91 } ] },
        { "type": "way", "id": 303,
          "tags": { "aerialway": "goods" },
          "geometry": [ { "lat": 46.50, "lon": 11.90 }, { "lat": 46.51, "lon": 11.91 } ] },
        { "type": "way", "id": 404,
          "tags": { "piste:type": "downhill" },
          "geometry": [ { "lat": 46.50, "lon": 11.90 } ] }
      ]
    }
    """

    func testParsesPistesAndLifts() throws {
        let features = try PisteService.parse(Data(sample.utf8))
        XCTAssertEqual(features.count, 2, "teleferica merci e pista con un solo punto vanno scartate")

        let piste = try XCTUnwrap(features.first { $0.id == 101 })
        XCTAssertEqual(piste.kind, .piste)
        XCTAssertEqual(piste.name, "Gran Risa")
        XCTAssertEqual(piste.difficulty, "intermediate")
        XCTAssertEqual(piste.coordinates.count, 2)

        let lift = try XCTUnwrap(features.first { $0.id == 202 })
        XCTAssertEqual(lift.kind, .lift)
        XCTAssertEqual(lift.name, "Seggiovia Piz Sorega")
    }

    func testBBoxAroundCenter() {
        let b = PisteService.BBox(center: .init(latitude: 46.0, longitude: 7.0), radiusKm: 11.1)
        XCTAssertEqual(b.latSpan, 0.2, accuracy: 1e-9)
        XCTAssertEqual(b.lonSpan, 0.2 / cos(46.0 * .pi / 180), accuracy: 1e-9)
        XCTAssertEqual(b.center.latitude, 46.0, accuracy: 1e-9)
    }

    func testBBoxCoveringFeatures() throws {
        let b = try XCTUnwrap(PisteService.BBox.covering([Coord(lat: 45.9, lon: 7.6), Coord(lat: 46.0, lon: 7.7)], margin: 0))
        XCTAssertEqual(b.south, 45.9); XCTAssertEqual(b.north, 46.0)
        XCTAssertEqual(b.west, 7.6); XCTAssertEqual(b.east, 7.7)
    }

    func testBBoxCoversPointsWithMargin() throws {
        let pts = [(46.50, 11.80), (46.55, 11.95)].map { lat, lon in
            TrackPoint(time: Date(), latitude: lat, longitude: lon, gpsAltitude: 0, horizontalAccuracy: 5,
                       verticalAccuracy: 5, speed: 0, course: 0, phase: .downhill)
        }
        let b = try XCTUnwrap(PisteService.bbox(for: pts, margin: 0.01))
        XCTAssertEqual(b.south, 46.49, accuracy: 1e-9)
        XCTAssertEqual(b.north, 46.56, accuracy: 1e-9)
        XCTAssertEqual(b.west, 11.79, accuracy: 1e-9)
        XCTAssertEqual(b.east, 11.96, accuracy: 1e-9)
    }
}
