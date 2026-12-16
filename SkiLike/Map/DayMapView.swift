import SwiftUI
import MapKit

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

/// La giornata sulla mappa: terreno 3D, piste e impianti OSM, la tua traccia sopra.
struct DayMapView: View {
    let sessionId: Int64
    @EnvironmentObject private var tracker: Tracker

    @State private var points: [TrackPoint] = []
    @State private var features: [SkiFeature] = []
    @State private var position: MapCameraPosition = .automatic
    @State private var show3D = true
    @State private var status: String?

    private var segments: [DayAnalyzer.Segment] {
        DayAnalyzer.segments(points).filter { $0.phase != .stationary && $0.points.count > 1 }
    }

    var body: some View {
        Map(position: $position) {
            // Prima piste e impianti, poi la traccia sopra
            ForEach(features) { f in
                MapPolyline(coordinates: f.coordinates)
                    .stroke(f.color, style: f.kind == .lift
                            ? StrokeStyle(lineWidth: 2, dash: [5, 3])
                            : StrokeStyle(lineWidth: 3, lineCap: .round))
            }
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                let isLift = seg.phase == .lift
                MapPolyline(coordinates: seg.points.map(\.coordinate))
                    .stroke(isLift ? Color.white : Color.yellow,
                            style: StrokeStyle(lineWidth: isLift ? 3 : 5, lineCap: .round,
                                               lineJoin: .round, dash: isLift ? [6, 4] : []))
            }
            if let first = points.first {
                Marker("Partenza", systemImage: "flag.fill", coordinate: first.coordinate)
                    .tint(.green)
            }
        }
        .mapStyle(show3D ? .hybrid(elevation: .realistic) : .standard(elevation: .flat))
        .mapControls {
            MapCompass()
            MapPitchToggle()
            MapScaleView()
        }
        .safeAreaInset(edge: .bottom) { legend }
        .navigationTitle("La tua giornata")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(show3D ? "2D" : "3D") {
                show3D.toggle()
                fitCamera()
            }
        }
        .task {
            points = tracker.points(session: sessionId)
            fitCamera()
            await loadPistes()
        }
    }

    private var legend: some View {
        VStack(spacing: 6) {
            HStack(spacing: 14) {
                chip(.yellow, "Le tue discese")
                chip(.white, "Le tue risalite")
            }
            HStack(spacing: 10) {
                chip(.blue, "Blu"); chip(.red, "Rossa"); chip(.black, "Nera"); chip(Color(white: 0.1), "Impianto")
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
            Capsule().fill(color).frame(width: 16, height: 5)
                .overlay(Capsule().stroke(.gray.opacity(0.5), lineWidth: 0.5))
            Text(label)
        }
    }

    private func fitCamera() {
        guard let box = PisteService.bbox(for: points, margin: 0.003) else { return }
        if show3D {
            // distanza della camera proporzionale all'area, inclinata a 60°
            let spanMeters = max(box.latSpan * 111_000,
                                 box.lonSpan * 111_000 * cos(box.center.latitude * .pi / 180))
            position = .camera(MapCamera(centerCoordinate: box.center,
                                         distance: max(spanMeters * 2.2, 1500),
                                         heading: 0, pitch: 60))
        } else {
            position = .region(MKCoordinateRegion(
                center: box.center,
                span: MKCoordinateSpan(latitudeDelta: box.latSpan * 1.2, longitudeDelta: box.lonSpan * 1.2)))
        }
    }

    private func loadPistes() async {
        guard let box = PisteService.bbox(for: points) else {
            status = "Nessun punto GPS in questa giornata."
            return
        }
        status = "Carico piste e impianti…"
        do {
            features = try await PisteService.features(session: sessionId, bbox: box)
            status = features.isEmpty ? "Nessuna pista OSM in quest'area." : nil
        } catch {
            status = "Piste non disponibili: serve la rete la prima volta."
        }
    }
}
