import SwiftUI
import MapKit

// Pezzi in comune tra la mappa della giornata e le mappe delle stazioni.

extension TrackPoint {
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

extension SkiFeature {
    /// Colori europei delle piste.
    var color: Color {
        if kind == .lift { return Color(white: 0.1) }
        switch difficulty {
        case "novice": return .green
        case "easy": return .blue
        case "intermediate": return .red
        case "advanced": return .black
        case "expert", "freeride", "extreme": return .orange
        default: return .purple
        }
    }
}

extension PisteService.BBox {
    /// Quadrato di `radiusKm` attorno a un punto.
    init(center: CLLocationCoordinate2D, radiusKm: Double) {
        let dLat = radiusKm / 111.0
        let dLon = radiusKm / (111.0 * max(cos(center.latitude * .pi / 180), 0.1))
        self.init(south: center.latitude - dLat, west: center.longitude - dLon,
                  north: center.latitude + dLat, east: center.longitude + dLon)
    }

    /// Il rettangolo che contiene tutte le coordinate, più un margine in gradi.
    static func covering(_ coords: [Coord], margin: Double) -> PisteService.BBox? {
        guard let f = coords.first else { return nil }
        var s = f.lat, n = f.lat, w = f.lon, e = f.lon
        for c in coords {
            s = min(s, c.lat); n = max(n, c.lat)
            w = min(w, c.lon); e = max(e, c.lon)
        }
        return PisteService.BBox(south: s - margin, west: w - margin, north: n + margin, east: e + margin)
    }

    /// Inquadratura: in 3D camera inclinata a 60°, in 2D vista dall'alto.
    func cameraPosition(threeD: Bool) -> MapCameraPosition {
        if threeD {
            let spanMeters = max(latSpan * 111_000,
                                 lonSpan * 111_000 * cos(center.latitude * .pi / 180))
            return .camera(MapCamera(centerCoordinate: center,
                                     distance: max(spanMeters * 2.2, 1500),
                                     heading: 0, pitch: 60))
        }
        return .region(MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: latSpan * 1.2, longitudeDelta: lonSpan * 1.2)))
    }
}

/// Piste (linee piene) e impianti (tratteggiati).
struct FeatureLines: MapContent {
    let features: [SkiFeature]

    var body: some MapContent {
        ForEach(features) { f in
            MapPolyline(coordinates: f.coordinates)
                .stroke(f.color, style: f.kind == .lift
                        ? StrokeStyle(lineWidth: 2, dash: [5, 3])
                        : StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }
}

/// Legenda in basso alla mappa.
struct MapLegend: View {
    var showTrack: Bool
    var status: String?

    var body: some View {
        VStack(spacing: 6) {
            if showTrack {
                HStack(spacing: 14) {
                    chip(.yellow, "Le tue discese")
                    chip(.white, "Le tue risalite")
                }
            }
            HStack(spacing: 10) {
                chip(.green, "Verde"); chip(.blue, "Blu"); chip(.red, "Rossa")
                chip(.black, "Nera"); chip(Color(white: 0.1), "Impianto")
            }
            if let status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.bottom, 4)
    }

    private func chip(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 14, height: 5)
                .overlay(Capsule().stroke(.gray.opacity(0.5), lineWidth: 0.5))
            Text(label)
        }
    }
}
