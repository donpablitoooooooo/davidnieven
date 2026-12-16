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

/// Conferma del download: anteprima dell'area, raggio, stima e avanzamento.
struct DownloadSheet: View {
    let place: PendingPlace
    @EnvironmentObject private var store: AreaStore
    @Environment(\.dismiss) private var dismiss

    @State private var radiusKm = 10.0
    @State private var position: MapCameraPosition = .automatic
    @State private var progress: Double?
    @State private var progressText = ""
    @State private var errorText: String?

    private var box: PisteService.BBox { PisteService.BBox(center: place.coordinate, radiusKm: radiusKm) }

    private var estimate: String {
        "al massimo circa \(ByteCountFormatter.string(fromByteCount: AreaStore.estimatedBytes(for: box), countStyle: .file))"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Map(position: $position) {
                    MapPolygon(coordinates: square)
                        .foregroundStyle(.blue.opacity(0.15))
                        .stroke(.blue, lineWidth: 2)
                    Marker(place.name, coordinate: place.coordinate)
                }
                .mapStyle(.standard(elevation: .realistic))
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12))

                Picker("Raggio", selection: $radiusKm) {
                    Text("5 km").tag(5.0)
                    Text("10 km").tag(10.0)
                    Text("20 km").tag(20.0)
                }
                .pickerStyle(.segmented)
                .disabled(progress != nil)

                Text("Scarica terreno 3D ad alta risoluzione, piste, impianti, boschi, cime e paesi. Poi la mappa funziona anche senza rete. Dimensione \(estimate): l'area viene ristretta a dove ci sono davvero le piste.")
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
            .onChange(of: radiusKm) { _, _ in fit() }
        }
    }

    private var square: [CLLocationCoordinate2D] {
        [CLLocationCoordinate2D(latitude: box.south, longitude: box.west),
         CLLocationCoordinate2D(latitude: box.south, longitude: box.east),
         CLLocationCoordinate2D(latitude: box.north, longitude: box.east),
         CLLocationCoordinate2D(latitude: box.north, longitude: box.west)]
    }

    private func fit() {
        withAnimation { position = .region(box.region) }
    }

    private func download() async {
        errorText = nil
        progress = 0
        defer { progress = nil }
        do {
            _ = try await store.download(name: place.name, subtitle: place.subtitle,
                                         searchBox: box, requirePistes: true) { value, text in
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
