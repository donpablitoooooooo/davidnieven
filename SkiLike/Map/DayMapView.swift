import SwiftUI
import MapKit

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
            FeatureLines(features: features)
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
        .safeAreaInset(edge: .bottom) { MapLegend(showTrack: true, status: status) }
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

    private func fitCamera() {
        guard let box = PisteService.bbox(for: points, margin: 0.003) else { return }
        position = box.cameraPosition(threeD: show3D)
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
