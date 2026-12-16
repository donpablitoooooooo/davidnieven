import Foundation

/// Scarica le tile di quota (formato Terrarium) dai Terrain Tiles su AWS Open Data:
/// gratuite, senza chiave, uso libero con attribuzione.
/// https://registry.opendata.aws/terrain-tiles/
enum DEMError: LocalizedError {
    case http(status: Int, tile: String)
    var errorDescription: String? {
        switch self {
        case let .http(status, tile): return "Terreno 3D: il server ha risposto \(status) per la tile \(tile)."
        }
    }
}

enum DEMDownloader {
    struct Tile: Hashable {
        let z, x, y: Int
    }

    static let zooms = 10...14
    static let urlTemplate = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/%d/%d/%d.png"
    static let averageTileBytes = 70_000   // per la stima prima del download
    static let maxInFlight = 8

    /// Coordinate di tile Web Mercator (schema XYZ) del punto.
    static func tileXY(lat: Double, lon: Double, z: Int) -> (x: Int, y: Int) {
        let n = pow(2.0, Double(z))
        let x = Int(floor((lon + 180) / 360 * n))
        let latRad = lat * .pi / 180
        let y = Int(floor((1 - log(tan(latRad) + 1 / cos(latRad)) / .pi) / 2 * n))
        let maxIndex = Int(n) - 1
        return (min(max(x, 0), maxIndex), min(max(y, 0), maxIndex))
    }

    static func tiles(for b: PisteService.BBox, zooms: ClosedRange<Int> = zooms) -> [Tile] {
        zooms.flatMap { z -> [Tile] in
            let nw = tileXY(lat: b.north, lon: b.west, z: z)
            let se = tileXY(lat: b.south, lon: b.east, z: z)
            return (nw.x...se.x).flatMap { x in (nw.y...se.y).map { Tile(z: z, x: x, y: $0) } }
        }
    }

    /// Scarica le tile in `dir/z/x/y.png`, 8 alla volta. Restituisce i byte totali.
    static func download(_ tiles: [Tile], to dir: URL,
                         progress: @MainActor (Int) -> Void) async throws -> Int64 {
        var done = 0
        var bytes: Int64 = 0
        try await withThrowingTaskGroup(of: Int64.self) { group in
            var next = 0
            while next < min(maxInFlight, tiles.count) {
                let t = tiles[next]
                group.addTask { try await fetch(t, to: dir) }
                next += 1
            }
            while let b = try await group.next() {
                bytes += b
                done += 1
                await progress(done)
                if next < tiles.count {
                    let t = tiles[next]
                    group.addTask { try await fetch(t, to: dir) }
                    next += 1
                }
            }
        }
        return bytes
    }

    private static func fetch(_ t: Tile, to dir: URL) async throws -> Int64 {
        let file = dir.appendingPathComponent("\(t.z)/\(t.x)/\(t.y).png")
        if let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber {
            return size.int64Value   // già scaricata
        }
        guard let url = URL(string: String(format: urlTemplate, t.z, t.x, t.y)) else { throw URLError(.badURL) }
        var lastError: Error = URLError(.unknown)
        for attempt in 0..<3 {
            do {
                let (data, resp) = try await URLSession.shared.data(from: url)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw DEMError.http(status: status, tile: "\(t.z)/\(t.x)/\(t.y)") }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
                return Int64(data.count)
            } catch {
                lastError = error
                try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 500_000_000)
            }
        }
        throw lastError
    }
}
