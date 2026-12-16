import Foundation
import CoreLocation

/// Una stazione (o la zona di una giornata) scaricata per l'uso offline.
struct SkiArea: Codable, Identifiable, Hashable {
    let id: UUID
    let name: String
    let subtitle: String
    let south, west, north, east: Double   // area della mappa
    let pistes: Int
    let lifts: Int
    let demTiles: Int
    let bytes: Int64
    let downloadedAt: Date

    var bbox: PisteService.BBox {
        PisteService.BBox(south: south, west: west, north: north, east: east)
    }
}

/// Descrizione letta dalla pagina della mappa.
struct AreaMeta: Codable {
    let bounds: [Double]   // [ovest, sud, est, nord]
    let demMinZoom: Int
    let demMaxZoom: Int
    let demPath: String        // es. "dem/{z}/{x}/{y}.webp"
    let demTileSize: Int
    let demAttribution: String
}

enum AreaError: LocalizedError {
    case noPistes
    var errorDescription: String? {
        switch self {
        case .noPistes: return "Nessuna pista trovata vicino a questo luogo. Prova a cercare il nome del comprensorio o di un paese con gli impianti."
        }
    }
}

/// Le mappe offline. Ogni area è una cartella in `Application Support/areas/<id>/`:
///   meta.json, pistes.geojson, landcover.geojson, labels.geojson, dem/{z}/{x}/{y}.webp|png
@MainActor
final class AreaStore: ObservableObject {
    @Published private(set) var areas: [SkiArea] = []

    nonisolated static var baseDir: URL {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("areas", isDirectory: true)
    }

    /// File temporanei per la mappa (tracce delle giornate).
    nonisolated static var tmpDir: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("skimap", isDirectory: true)
    }

    private var indexURL: URL { Self.baseDir.appendingPathComponent("index-v2.json") }

    init() {
        try? FileManager.default.createDirectory(at: Self.baseDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: Self.tmpDir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let saved = try? JSONDecoder().decode([SkiArea].self, from: data) {
            areas = saved
        }
    }

    /// L'area scaricata che contiene un punto (per la mappa di una giornata).
    func area(containing c: CLLocationCoordinate2D) -> SkiArea? {
        areas.first { $0.bbox.contains(c) }
    }

    /// Scarica un comprensorio intero partendo dal punto trovato con la ricerca:
    /// l'area si calcola da sola attorno alle piste.
    func downloadResort(name: String, subtitle: String, around center: CLLocationCoordinate2D,
                        progress: @escaping @MainActor (Double, String) -> Void) async throws -> SkiArea {
        let found = try await PisteService.resortBox(around: center) { text in progress(0.01, text) }
        return try await download(name: name, subtitle: subtitle, searchBox: found.box, requirePistes: true,
                                  prefetched: found.core, progress: progress)
    }

    /// Scarica tutto quello che serve per vedere l'area offline in 3D.
    /// - Parameter requirePistes: per una stazione cercata sì; per la zona di una giornata no.
    func download(name: String, subtitle: String, searchBox: PisteService.BBox, requirePistes: Bool,
                  prefetched: PisteService.OSMData? = nil,
                  progress: @escaping @MainActor (Double, String) -> Void) async throws -> SkiArea {
        progress(0.02, "Piste, impianti e boschi…")
        var raw = try await PisteService.fetchAll(searchBox, includeCore: prefetched == nil) { done, total in
            progress(0.02 + 0.08 * Double(done) / Double(max(total, 1)),
                     "Piste, impianti e boschi: blocco \(min(done + 1, total))/\(total)")
        }
        if let prefetched {
            raw.features = prefetched.features
            raw.labels = prefetched.labels
        }

        // Area della mappa: dove ci sono piste e impianti, con un margine di montagna attorno,
        // ma mai fuori dal quadrato scelto. Overpass restituisce per intero le vie che toccano
        // il quadrato, quindi si considerano solo i punti dentro e poi si ritaglia tutto.
        let inside = raw.features.flatMap(\.coords).filter(searchBox.contains)
        let mapBox = PisteService.BBox.covering(inside, margin: 0.02)?.intersection(searchBox) ?? searchBox
        let osm = raw.clipped(to: mapBox)
        if requirePistes && osm.features.isEmpty { throw AreaError.noPistes }

        let id = UUID()
        let dir = Self.baseDir.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try GeoJSON.pistes(osm.features).write(to: dir.appendingPathComponent("pistes.geojson"))
            try GeoJSON.land(osm.land).write(to: dir.appendingPathComponent("landcover.geojson"))
            try GeoJSON.labels(osm.labels).write(to: dir.appendingPathComponent("labels.geojson"))

            // Terreno: Mapterhorn (alta risoluzione); se non risponde, Terrain Tiles AWS
            let demDir = dir.appendingPathComponent("dem")
            let dem: DEMResult
            do {
                dem = try await downloadDEM(mapBox, source: DEMDownloader.mapterhorn, to: demDir, progress: progress)
            } catch {
                print("[dem] Mapterhorn non disponibile (\(error.localizedDescription)), uso AWS")
                try? FileManager.default.removeItem(at: demDir)
                dem = try await downloadDEM(mapBox, source: DEMDownloader.awsTerrarium, to: demDir, progress: progress)
            }
            let tileCount = dem.tiles
            let bytes = dem.bytes

            let meta = AreaMeta(bounds: [mapBox.west, mapBox.south, mapBox.east, mapBox.north],
                                demMinZoom: DEMDownloader.minZoom,
                                demMaxZoom: dem.maxZoom,
                                demPath: "dem/{z}/{x}/{y}.\(dem.source.fileExtension)",
                                demTileSize: dem.source.tileSize,
                                demAttribution: dem.source.attribution)
            try JSONEncoder().encode(meta).write(to: dir.appendingPathComponent("meta.json"))

            let area = SkiArea(id: id, name: name, subtitle: subtitle,
                               south: mapBox.south, west: mapBox.west, north: mapBox.north, east: mapBox.east,
                               pistes: osm.features.filter { $0.kind == .piste }.count,
                               lifts: osm.features.filter { $0.kind == .lift }.count,
                               demTiles: tileCount, bytes: bytes, downloadedAt: Date())
            areas.insert(area, at: 0)
            saveIndex()
            return area
        } catch {
            try? FileManager.default.removeItem(at: dir)   // niente aree a metà
            throw error
        }
    }

    private struct DEMResult {
        let source: DEMDownloader.Source
        let maxZoom: Int
        let tiles: Int
        let bytes: Int64
    }

    /// Scarica il terreno un livello di zoom alla volta. Se i livelli più dettagliati non esistono
    /// per quella zona (404 oltre z12), si ferma all'ultimo livello completo.
    private func downloadDEM(_ box: PisteService.BBox, source: DEMDownloader.Source, to dir: URL,
                             progress: @escaping @MainActor (Double, String) -> Void) async throws -> DEMResult {
        let zooms = DEMDownloader.zooms(for: box, source: source)
        let total = DEMDownloader.tiles(for: box, zooms: zooms).count
        var done = 0, bytes: Int64 = 0, maxZoom = zooms.lowerBound
        progress(0.1, "Terreno 3D (\(source.name)): 0/\(total)")

        for z in zooms {
            let level = DEMDownloader.tiles(for: box, zooms: z...z)
            let before = done
            do {
                bytes += try await DEMDownloader.download(level, from: source, to: dir) { n in
                    let current = before + n
                    progress(0.1 + 0.9 * Double(current) / Double(max(total, 1)),
                             "Terreno 3D (\(source.name)): \(current)/\(total)")
                }
            } catch DEMError.http(let status, _) where status == 404 && z > 12 {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(z)"))
                break   // nessun dato più dettagliato qui: MapLibre ingrandisce il livello precedente
            }
            done += level.count
            maxZoom = z
        }
        return DEMResult(source: source, maxZoom: maxZoom, tiles: done, bytes: bytes)
    }

    func delete(_ area: SkiArea) {
        try? FileManager.default.removeItem(at: Self.baseDir.appendingPathComponent(area.id.uuidString))
        areas.removeAll { $0.id == area.id }
        saveIndex()
    }

    private func saveIndex() {
        try? JSONEncoder().encode(areas).write(to: indexURL, options: .atomic)
    }
}
