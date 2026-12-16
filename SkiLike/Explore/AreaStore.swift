import Foundation
import CoreLocation

/// Una stazione (o zona) scaricata: piste e impianti salvati sul telefono.
struct SkiArea: Codable, Identifiable, Hashable {
    let id: UUID
    let name: String
    let subtitle: String
    let south, west, north, east: Double
    let pistes: Int
    let lifts: Int
    let downloadedAt: Date

    var bbox: PisteService.BBox {
        PisteService.BBox(south: south, west: west, north: north, east: east)
    }
}

enum AreaError: LocalizedError {
    case noPistes
    var errorDescription: String? {
        switch self {
        case .noPistes: return "Nessuna pista trovata in quest'area. Prova ad allargare il raggio."
        }
    }
}

/// Le mappe scaricate: un indice più un file JSON di piste per area,
/// in `Application Support/areas/`. Dopo il download funzionano offline.
@MainActor
final class AreaStore: ObservableObject {
    @Published private(set) var areas: [SkiArea] = []

    private let dir: URL
    private var indexURL: URL { dir.appendingPathComponent("index.json") }

    init() {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        dir = base.appendingPathComponent("areas", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let saved = try? JSONDecoder().decode([SkiArea].self, from: data) {
            areas = saved
        }
    }

    /// Scarica piste e impianti in un raggio attorno al punto cercato e li salva.
    func download(name: String, subtitle: String,
                  center: CLLocationCoordinate2D, radiusKm: Double) async throws -> SkiArea {
        let searchBox = PisteService.BBox(center: center, radiusKm: radiusKm)
        let features = try await PisteService.fetch(searchBox)
        guard !features.isEmpty else { throw AreaError.noPistes }

        // Restringe l'area a dove ci sono davvero piste e impianti
        let box = PisteService.BBox.covering(features.flatMap(\.coords), margin: 0.005) ?? searchBox
        let area = SkiArea(id: UUID(), name: name, subtitle: subtitle,
                           south: box.south, west: box.west, north: box.north, east: box.east,
                           pistes: features.filter { $0.kind == .piste }.count,
                           lifts: features.filter { $0.kind == .lift }.count,
                           downloadedAt: Date())
        try JSONEncoder().encode(features).write(to: fileURL(area), options: .atomic)
        areas.insert(area, at: 0)
        saveIndex()
        return area
    }

    func features(for area: SkiArea) -> [SkiFeature] {
        guard let data = try? Data(contentsOf: fileURL(area)) else { return [] }
        return (try? JSONDecoder().decode([SkiFeature].self, from: data)) ?? []
    }

    func delete(_ area: SkiArea) {
        try? FileManager.default.removeItem(at: fileURL(area))
        areas.removeAll { $0.id == area.id }
        saveIndex()
    }

    private func fileURL(_ area: SkiArea) -> URL {
        dir.appendingPathComponent("\(area.id.uuidString).json")
    }

    private func saveIndex() {
        try? JSONEncoder().encode(areas).write(to: indexURL, options: .atomic)
    }
}
