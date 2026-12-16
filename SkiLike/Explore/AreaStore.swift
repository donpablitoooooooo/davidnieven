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
}

enum AreaError: LocalizedError {
    case noPistes
    var errorDescription: String? {
        switch self {
        case .noPistes: return "Nessuna pista trovata in quest'area. Prova ad allargare il raggio."
        }
    }
}

/// Le mappe offline. Ogni area è una cartella in `Application Support/areas/<id>/`:
///   meta.json, pistes.geojson, landcover.geojson, dem/{z}/{x}/{y}.png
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

    /// Stima del numero di tile di terreno per un'area.
    static func estimatedTiles(for box: PisteService.BBox) -> Int {
        DEMDownloader.tiles(for: box.expanded(by: 0.02)).count
    }

    /// Scarica tutto quello che serve per vedere l'area offline in 3D.
    /// - Parameter requirePistes: per una stazione cercata sì; per la zona di una giornata no.
    func download(name: String, subtitle: String, searchBox: PisteService.BBox, requirePistes: Bool,
                  progress: @escaping @MainActor (Double, String) -> Void) async throws -> SkiArea {
        progress(0.02, "Piste, impianti e boschi…")
        let osm = try await PisteService.fetchAll(searchBox)
        if requirePistes && osm.features.isEmpty { throw AreaError.noPistes }

        // Area della mappa: dove ci sono piste e impianti, più un margine di montagna attorno
        let core = PisteService.BBox.covering(osm.features.flatMap(\.coords), margin: 0.005) ?? searchBox
        let mapBox = core.expanded(by: 0.02)

        let id = UUID()
        let dir = Self.baseDir.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try GeoJSON.pistes(osm.features).write(to: dir.appendingPathComponent("pistes.geojson"))
            try GeoJSON.land(osm.land).write(to: dir.appendingPathComponent("landcover.geojson"))

            let tiles = DEMDownloader.tiles(for: mapBox)
            progress(0.1, "Terreno 3D: 0/\(tiles.count)")
            let bytes = try await DEMDownloader.download(tiles, to: dir.appendingPathComponent("dem")) { done in
                progress(0.1 + 0.9 * Double(done) / Double(max(tiles.count, 1)), "Terreno 3D: \(done)/\(tiles.count)")
            }

            let meta = AreaMeta(bounds: [mapBox.west, mapBox.south, mapBox.east, mapBox.north],
                                demMinZoom: DEMDownloader.zooms.lowerBound,
                                demMaxZoom: DEMDownloader.zooms.upperBound)
            try JSONEncoder().encode(meta).write(to: dir.appendingPathComponent("meta.json"))

            let area = SkiArea(id: id, name: name, subtitle: subtitle,
                               south: mapBox.south, west: mapBox.west, north: mapBox.north, east: mapBox.east,
                               pistes: osm.features.filter { $0.kind == .piste }.count,
                               lifts: osm.features.filter { $0.kind == .lift }.count,
                               demTiles: tiles.count, bytes: bytes, downloadedAt: Date())
            areas.insert(area, at: 0)
            saveIndex()
            return area
        } catch {
            try? FileManager.default.removeItem(at: dir)   // niente aree a metà
            throw error
        }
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
