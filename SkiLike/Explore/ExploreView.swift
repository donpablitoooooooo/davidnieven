import SwiftUI
import MapKit

/// Luogo scelto dalla ricerca, in attesa di download.
struct PendingPlace: Identifiable {
    let id = UUID()
    let name: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
}

/// Cerca una stazione o una zona (online), scaricala, navigala in 3D (offline).
struct ExploreView: View {
    @EnvironmentObject private var store: AreaStore
    @StateObject private var search = PlaceSearch()
    @State private var pending: PendingPlace?
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            List {
                if !search.query.isEmpty {
                    Section("Risultati") {
                        ForEach(search.results, id: \.self) { c in
                            Button {
                                Task { await pick(c) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.title).foregroundStyle(.primary)
                                    if !c.subtitle.isEmpty {
                                        Text(c.subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                Section("Le tue mappe offline") {
                    if store.areas.isEmpty {
                        Text("Cerca una stazione, per esempio \"Cervinia\" o \"Val Gardena\", e scarica terreno 3D e piste.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.areas) { area in
                        NavigationLink {
                            AreaMapView(area: area)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(area.name).font(.headline)
                                Text("\(area.pistes) piste · \(area.lifts) impianti · \(ByteCountFormatter.string(fromByteCount: area.bytes, countStyle: .file))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) { store.delete(area) } label: {
                                Label("Elimina mappa", systemImage: "trash")
                            }
                        }
                    }
                    .onDelete { offsets in
                        let doomed = offsets.map { store.areas[$0] }
                        doomed.forEach { store.delete($0) }
                    }
                }
            }
            .navigationTitle("Esplora")
            .toolbar {
                if !store.areas.isEmpty { EditButton() }   // "Modifica": compare il pulsante rosso per eliminare
            }
            .searchable(text: $search.query, prompt: "Stazione o zona")
            .sheet(item: $pending) { place in
                DownloadSheet(place: place)
                    .environmentObject(store)
            }
            .alert("Ricerca", isPresented: Binding(get: { errorText != nil },
                                                   set: { if !$0 { errorText = nil } })) {
                Button("OK") { errorText = nil }
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private func pick(_ c: MKLocalSearchCompletion) async {
        do {
            let r = try await search.resolve(c)
            pending = PendingPlace(name: r.name, subtitle: c.subtitle, coordinate: r.coordinate)
        } catch {
            errorText = "Non trovo questo luogo: \(error.localizedDescription)"
        }
    }
}

/// Conferma del download: anteprima del luogo e avanzamento. L'area si calcola da sola attorno alle piste.
struct DownloadSheet: View {
    let place: PendingPlace
    @EnvironmentObject private var store: AreaStore
    @Environment(\.dismiss) private var dismiss

    @State private var position: MapCameraPosition = .automatic
    @State private var progress: Double?
    @State private var progressText = ""
    @State private var errorText: String?

    /// Solo per l'anteprima: l'area vera si calcola durante il download, attorno alle piste.
    private var previewBox: PisteService.BBox { PisteService.BBox(center: place.coordinate, radiusKm: 6) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Map(position: $position) {
                    Marker(place.name, coordinate: place.coordinate)
                }
                .mapStyle(.standard(elevation: .realistic))
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12))

                Text("Scarica tutto il comprensorio: l'app trova da sola dove sono piste e impianti e prende terreno 3D, boschi, cime e paesi attorno. Poi la mappa funziona anche senza rete. Di solito servono uno o due minuti.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)

                if let progress {
                    ProgressView(value: progress) { Text(progressText).font(.footnote) }
                } else {
                    Button {
                        Task { await download() }
                    } label: {
                        Label("Scarica", systemImage: "arrow.down.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }

                if let errorText {
                    Text(errorText).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }
                Spacer()
            }
            .padding()
            .navigationTitle(place.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            }
            .interactiveDismissDisabled(progress != nil)
            .onAppear { fit() }
        }
    }

    private func fit() {
        withAnimation { position = .region(previewBox.region) }
    }

    private func download() async {
        errorText = nil
        progress = 0
        defer { progress = nil }
        do {
            _ = try await store.downloadResort(name: place.name, subtitle: place.subtitle,
                                               around: place.coordinate) { value, text in
                progress = value
                progressText = text
            }
            dismiss()
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription
                ?? "Download non riuscito: \(error.localizedDescription)"
        }
    }
}

/// Una stazione scaricata, in 3D e offline.
struct AreaMapView: View {
    let area: SkiArea
    @State private var threeD = true

    var body: some View {
        SkiMapView(areaId: area.id, threeD: threeD)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(area.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button(threeD ? "2D" : "3D") { threeD.toggle() }
            }
    }
}
