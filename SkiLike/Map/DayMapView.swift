import SwiftUI

/// La giornata in 3D sopra la mappa offline della zona.
/// Usa una stazione già scaricata da Esplora se contiene la traccia,
/// altrimenti propone di scaricare la zona della giornata (serve la rete una volta).
struct DayMapView: View {
    let sessionId: Int64
    @EnvironmentObject private var tracker: Tracker
    @EnvironmentObject private var store: AreaStore

    @State private var points: [TrackPoint] = []
    @State private var trackFile: String?
    @State private var threeD = true
    @State private var progress: Double?
    @State private var progressText = ""
    @State private var errorText: String?

    private var trackBox: PisteService.BBox? { PisteService.bbox(for: points, margin: 0.002) }
    private var area: SkiArea? { trackBox.flatMap { store.area(containing: $0.center) } }

    var body: some View {
        Group {
            if let area, let trackFile {
                SkiMapView(areaId: area.id, trackFile: trackFile, threeD: threeD)
                    .ignoresSafeArea(edges: .bottom)
            } else if points.isEmpty {
                ContentUnavailableView("Nessun punto GPS", systemImage: "location.slash",
                                       description: Text("In questa giornata non ci sono posizioni registrate."))
            } else {
                downloadPrompt
            }
        }
        .navigationTitle("La tua giornata")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if area != nil {
                Button(threeD ? "2D" : "3D") { threeD.toggle() }
            }
        }
        .task {
            points = tracker.points(session: sessionId)
            trackFile = writeTrack()
        }
    }

    private var downloadPrompt: some View {
        VStack(spacing: 16) {
            ContentUnavailableView("Mappa 3D non ancora scaricata", systemImage: "mountain.2",
                                   description: Text("Scarica terreno 3D e piste della zona di questa giornata. Serve la rete solo adesso, poi funziona offline."))
            if let progress {
                ProgressView(value: progress) { Text(progressText).font(.footnote) }
                    .padding(.horizontal)
            } else {
                Button {
                    Task { await downloadZone() }
                } label: {
                    Label("Scarica la zona", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
            }
            if let errorText {
                Text(errorText).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
        }
        .padding()
    }

    private func writeTrack() -> String? {
        guard !points.isEmpty else { return nil }
        let name = "track-\(sessionId).geojson"
        let url = AreaStore.tmpDir.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: AreaStore.tmpDir, withIntermediateDirectories: true)
        do {
            try GeoJSON.track(points).write(to: url, options: .atomic)
            return name
        } catch {
            errorText = "Traccia: \(error.localizedDescription)"
            return nil
        }
    }

    private func downloadZone() async {
        guard let box = trackBox else { return }
        errorText = nil
        progress = 0
        defer { progress = nil }
        let day = points.first?.time.formatted(date: .abbreviated, time: .omitted) ?? ""
        do {
            _ = try await store.download(name: "Giornata del \(day)", subtitle: "Zona di una giornata",
                                         searchBox: box.expanded(by: 0.01), requirePistes: false) { value, text in
                progress = value
                progressText = text
            }
        } catch {
            errorText = "Download non riuscito: \(error.localizedDescription)"
        }
    }
}
