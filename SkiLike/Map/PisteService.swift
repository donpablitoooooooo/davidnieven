import Foundation
import CoreLocation

/// Una pista o un impianto preso da OpenStreetMap.
struct SkiFeature: Codable, Identifiable {
    enum Kind: String, Codable { case piste, lift }

    let id: Int64
    let kind: Kind
    let name: String?
    let difficulty: String?   // piste:difficulty (novice, easy, intermediate, advanced, expert, freeride)
    let coords: [Coord]

    var coordinates: [CLLocationCoordinate2D] {
        coords.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
    }
}

struct Coord: Codable {
    let lat: Double
    let lon: Double
}

/// Piste e impianti da OpenStreetMap tramite l'API pubblica Overpass (gratuita).
/// Scarica una volta sola l'area della giornata (serve la rete, per esempio la sera in hotel),
/// poi resta in cache su disco e funziona offline.
enum PisteService {
    static let endpoint = URL(string: "https://overpass-api.de/api/interpreter")!
    static let maxSpan = 0.6   // gradi: oltre è una zona troppo grande per una giornata di sci

    struct BBox {
        let south, west, north, east: Double
        var center: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2)
        }
        var latSpan: Double { north - south }
        var lonSpan: Double { east - west }
    }

    static func bbox(for points: [TrackPoint], margin: Double = 0.01) -> BBox? {
        guard let f = points.first else { return nil }
        var s = f.latitude, n = f.latitude, w = f.longitude, e = f.longitude
        for p in points {
            s = min(s, p.latitude); n = max(n, p.latitude)
            w = min(w, p.longitude); e = max(e, p.longitude)
        }
        return BBox(south: s - margin, west: w - margin, north: n + margin, east: e + margin)
    }

    /// Dalla cache se c'è, altrimenti dalla rete (e poi in cache).
    static func features(session id: Int64, bbox: BBox) async throws -> [SkiFeature] {
        let url = try cacheURL(session: id)
        if let data = try? Data(contentsOf: url),
           let cached = try? JSONDecoder().decode([SkiFeature].self, from: data) {
            return cached
        }
        guard bbox.latSpan <= maxSpan, bbox.lonSpan <= maxSpan else { return [] }
        let fetched = try await fetch(bbox)
        try? JSONEncoder().encode(fetched).write(to: url, options: .atomic)
        return fetched
    }

    static func fetch(_ b: BBox) async throws -> [SkiFeature] {
        let box = String(format: "%.5f,%.5f,%.5f,%.5f", b.south, b.west, b.north, b.east)
        let query = """
        [out:json][timeout:90];
        (way["piste:type"="downhill"](\(box));way["aerialway"](\(box)););
        out geom;
        """
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("SkiLike/0.1 (iOS)", forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(("data=" + (query.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")).utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try parse(data)
    }

    // MARK: - Parsing della risposta Overpass

    private struct OverpassResponse: Decodable {
        let elements: [Element]
        struct Element: Decodable {
            let type: String
            let id: Int64
            let tags: [String: String]?
            let geometry: [Coord]?
        }
    }

    private static let ignoredLifts: Set<String> = ["goods", "zip_line", "pylon", "station"]

    static func parse(_ data: Data) throws -> [SkiFeature] {
        let response = try JSONDecoder().decode(OverpassResponse.self, from: data)
        return response.elements.compactMap { e in
            guard e.type == "way", let geometry = e.geometry, geometry.count > 1 else { return nil }
            let tags = e.tags ?? [:]
            if tags["piste:type"] == "downhill" {
                return SkiFeature(id: e.id, kind: .piste, name: tags["piste:name"] ?? tags["name"],
                                  difficulty: tags["piste:difficulty"], coords: geometry)
            }
            if let lift = tags["aerialway"], !ignoredLifts.contains(lift) {
                return SkiFeature(id: e.id, kind: .lift, name: tags["name"], difficulty: nil, coords: geometry)
            }
            return nil
        }
    }

    private static func cacheURL(session id: Int64) throws -> URL {
        let dir = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("pistes", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("session-\(id).json")
    }
}
