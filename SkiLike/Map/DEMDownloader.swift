import Foundation

enum DEMError: LocalizedError {
    case http(status: Int, tile: String)
    var errorDescription: String? {
        switch self {
        case let .http(status, tile): return "Terreno 3D: il server ha risposto \(status) per la tile \(tile)."
        }
    }
}

/// Scarica le tile di quota (codifica Terrarium) per l'uso offline.
enum DEMDownloader {
    struct Tile: Hashable {
        let z, x, y: Int
    }

    /// Una sorgente di tile di quota.
    struct Source {
        let name: String
        let urlTemplate: String     // con {z} {x} {y}
        let fileExtension: String
        let tileSize: Int
        let maxZoom: Int
        let attribution: String
        let averageTileBytes: Int   // per le stime
    }

    /// Mapterhorn: Copernicus 30 m nel mondo + LiDAR nazionali ad alta risoluzione in Europa
    /// (Spagna, Francia, Italia, Austria, Svizzera…). https://mapterhorn.com
    static let mapterhorn = Source(
        name: "Mapterhorn",
        urlTemplate: "https://tiles.mapterhorn.com/{z}/{x}/{y}.webp",
        fileExtension: "webp", tileSize: 512, maxZoom: 16,
        attribution: "<a href=\"https://mapterhorn.com/attribution\">© Mapterhorn</a>",
        averageTileBytes: 150_000)

    /// Terrain Tiles su AWS Open Data (Mapzen): riserva, circa 30 m in Europa.
    static let awsTerrarium = Source(
        name: "Terrain Tiles AWS",
        urlTemplate: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png",
        fileExtension: "png", tileSize: 256, maxZoom: 14,
        attribution: "Terreno: Terrain Tiles (Mapzen/AWS)",
        averageTileBytes: 70_000)

    static let minZoom = 10
    /// Oltre questo numero di tile al livello più dettagliato si scende di un livello.
    static let maxTilesAtTopZoom = 600
    static let maxInFlight = 8

    /// Livelli di zoom da scaricare: il più dettagliato possibile, ma senza esagerare con le aree grandi.
    static func zooms(for box: PisteService.BBox, source: Source) -> ClosedRange<Int> {
        var top = source.maxZoom
        while top > minZoom + 2, tiles(for: box, zooms: top...top).count > maxTilesAtTopZoom {
            top -= 1
        }
        return minZoom...top
    }

    /// Coordinate di tile Web Mercator (schema XYZ) del punto.
    static func tileXY(lat: Double, lon: Double, z: Int) -> (x: Int, y: Int) {
        let n = pow(2.0, Double(z))
        let x = Int(floor((lon + 180) / 360 * n))
        let latRad = lat * .pi / 180
        let y = Int(floor((1 - log(tan(latRad) + 1 / cos(latRad)) / .pi) / 2 * n))
        let maxIndex = Int(n) - 1
        return (min(max(x, 0), maxIndex), min(max(y, 0), maxIndex))
    }

    static func tiles(for b: PisteService.BBox, zooms: ClosedRange<Int>) -> [Tile] {
        zooms.flatMap { z -> [Tile] in
            let nw = tileXY(lat: b.north, lon: b.west, z: z)
            let se = tileXY(lat: b.south, lon: b.east, z: z)
            return (nw.x...se.x).flatMap { x in (nw.y...se.y).map { Tile(z: z, x: x, y: $0) } }
        }
    }

    /// Scarica le tile in `dir/z/x/y.ext`, 8 alla volta. Restituisce i byte totali.
    static func download(_ tiles: [Tile], from source: Source, to dir: URL,
                         progress: @MainActor (Int) -> Void) async throws -> Int64 {
        var done = 0
        var bytes: Int64 = 0
        try await withThrowingTaskGroup(of: Int64.self) { group in
            var next = 0
            while next < min(maxInFlight, tiles.count) {
                let t = tiles[next]
                group.addTask { try await fetch(t, from: source, to: dir) }
                next += 1
            }
            while let b = try await group.next() {
                bytes += b
                done += 1
                await progress(done)
                if next < tiles.count {
                    let t = tiles[next]
                    group.addTask { try await fetch(t, from: source, to: dir) }
                    next += 1
                }
            }
        }
        return bytes
    }

    private static func fetch(_ t: Tile, from source: Source, to dir: URL) async throws -> Int64 {
        let file = dir.appendingPathComponent("\(t.z)/\(t.x)/\(t.y).\(source.fileExtension)")
        if let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber {
            return size.int64Value   // già scaricata
        }
        let urlString = source.urlTemplate
            .replacingOccurrences(of: "{z}", with: "\(t.z)")
            .replacingOccurrences(of: "{x}", with: "\(t.x)")
            .replacingOccurrences(of: "{y}", with: "\(t.y)")
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.setValue("SkiLike/0.1 (iOS app; github.com/donpablitoooooooo/davidnieven)", forHTTPHeaderField: "User-Agent")

        var lastError: Error = URLError(.unknown)
        for attempt in 0..<3 {
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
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
