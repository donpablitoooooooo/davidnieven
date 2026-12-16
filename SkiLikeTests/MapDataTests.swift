import XCTest
@testable import SkiLike

final class MapDataTests: XCTestCase {

    // MARK: - Tile del terreno

    func testTileXYKnownValues() {
        XCTAssertTrue(DEMDownloader.tileXY(lat: 0, lon: 0, z: 0) == (0, 0))
        XCTAssertTrue(DEMDownloader.tileXY(lat: 0.1, lon: 0.1, z: 1) == (1, 0))
        XCTAssertTrue(DEMDownloader.tileXY(lat: -0.1, lon: -0.1, z: 1) == (0, 1))
        // Cervinia (45.936, 7.630) a z10: tile 533, 364
        XCTAssertTrue(DEMDownloader.tileXY(lat: 45.936, lon: 7.630, z: 10) == (533, 364))
    }

    func testTilesCoverAllZoomsAndGrow() {
        let box = PisteService.BBox(south: 45.90, west: 7.60, north: 45.98, east: 7.72)
        let tiles = DEMDownloader.tiles(for: box, zooms: 10...14)
        let zooms = Set(tiles.map(\.z))
        XCTAssertEqual(zooms, Set(10...14))
        let z13 = tiles.filter { $0.z == 13 }.count
        let z14 = tiles.filter { $0.z == 14 }.count
        XCTAssertGreaterThan(z14, z13)
        XCTAssertEqual(Set(tiles).count, tiles.count, "nessuna tile doppia")
    }

    func testZoomsStepDownForLargeAreas() {
        let small = PisteService.BBox(south: 42.56, west: 0.52, north: 42.60, east: 0.58)   // ~4 km
        let large = PisteService.BBox(south: 42.30, west: 0.30, north: 42.90, east: 0.90)   // ~60 km
        XCTAssertEqual(DEMDownloader.zooms(for: small, source: DEMDownloader.mapterhorn).upperBound, 16)
        XCTAssertLessThan(DEMDownloader.zooms(for: large, source: DEMDownloader.mapterhorn).upperBound, 16)
        XCTAssertLessThanOrEqual(
            DEMDownloader.tiles(for: large, zooms: DEMDownloader.zooms(for: large, source: DEMDownloader.mapterhorn).upperBound...DEMDownloader.zooms(for: large, source: DEMDownloader.mapterhorn).upperBound).count,
            DEMDownloader.maxTilesAtTopZoom)
    }

    func testParsesPeaksAndVillages() throws {
        let json = """
        { "elements": [
          { "type": "node", "id": 1, "lat": 42.55, "lon": 0.55, "tags": { "natural": "peak", "name": "Tuca de Cerler", "ele": "2409 m" } },
          { "type": "node", "id": 2, "lat": 42.59, "lon": 0.54, "tags": { "place": "village", "name": "Cerler" } },
          { "type": "node", "id": 3, "lat": 42.59, "lon": 0.54, "tags": { "natural": "peak" } }
        ] }
        """
        let r = try PisteService.parseAll(Data(json.utf8))
        XCTAssertEqual(r.labels.count, 2, "una cima senza nome non serve")
        XCTAssertEqual(r.labels.first { $0.kind == .peak }?.ele, 2409)
        XCTAssertEqual(r.labels.first { $0.kind == .place }?.rank, "village")
    }

    // MARK: - OSM: copertura del suolo

    private let landSample = """
    { "elements": [
      { "type": "way", "id": 1, "tags": { "natural": "wood" },
        "geometry": [ {"lat":46.0,"lon":7.0}, {"lat":46.0,"lon":7.1}, {"lat":46.1,"lon":7.1}, {"lat":46.0,"lon":7.0} ] },
      { "type": "way", "id": 2, "tags": { "landuse": "forest" },
        "geometry": [ {"lat":46.0,"lon":7.0}, {"lat":46.0,"lon":7.1} ] },
      { "type": "relation", "id": 3, "tags": { "natural": "glacier", "type": "multipolygon" },
        "members": [
          { "type": "way", "ref": 10, "role": "outer",
            "geometry": [ {"lat":45.9,"lon":7.6}, {"lat":45.9,"lon":7.7}, {"lat":46.0,"lon":7.7}, {"lat":45.9,"lon":7.6} ] },
          { "type": "way", "ref": 11, "role": "inner",
            "geometry": [ {"lat":45.95,"lon":7.65}, {"lat":45.95,"lon":7.66}, {"lat":45.96,"lon":7.66}, {"lat":45.95,"lon":7.65} ] }
        ] },
      { "type": "way", "id": 4, "tags": { "aerialway": "gondola", "name": "Cabinovia" },
        "geometry": [ {"lat":45.9,"lon":7.6}, {"lat":45.95,"lon":7.65} ] }
    ] }
    """

    func testParsesLandcoverAndLiftType() throws {
        let r = try PisteService.parseAll(Data(landSample.utf8))
        XCTAssertEqual(r.land.count, 2, "il bosco aperto e l'anello interno vanno scartati")
        XCTAssertEqual(Set(r.land.map(\.kind)), [.forest, .glacier])
        XCTAssertEqual(r.features.count, 1)
        XCTAssertEqual(r.features.first?.liftType, "gondola")
    }

    // MARK: - GeoJSON

    func testTrackGeoJSONHasOneLinePerSegment() throws {
        let t0 = Date()
        func p(_ i: Int, _ phase: SkiPhase) -> TrackPoint {
            TrackPoint(time: t0 + Double(i), latitude: 46 + Double(i) * 0.001, longitude: 7, gpsAltitude: 0,
                       horizontalAccuracy: 5, verticalAccuracy: 5, speed: 5, course: 0, phase: phase)
        }
        let points = [p(0, .lift), p(1, .lift), p(2, .downhill), p(3, .downhill), p(4, .stationary)]
        let obj = try JSONSerialization.jsonObject(with: GeoJSON.track(points)) as? [String: Any]
        let features = try XCTUnwrap(obj?["features"] as? [[String: Any]])
        XCTAssertEqual(features.count, 2)
        let phases = features.compactMap { ($0["properties"] as? [String: Any])?["phase"] as? String }
        XCTAssertEqual(phases, ["lift", "downhill"])
        let coords = (features[0]["geometry"] as? [String: Any])?["coordinates"] as? [[Double]]
        XCTAssertEqual(coords?.first?[0], 7, "GeoJSON vuole [lon, lat]")
    }
}
