import SwiftUI
import MapKit

/// Luogo scelto dalla ricerca, in attesa di download.
struct PendingPlace: Identifiable {
    let id = UUID()
    let name: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
}

/// Cerca una stazione o una zona, scarica le sue piste, naviga le mappe scaricate.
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

                Section("Le tue mappe") {
                    if store.areas.isEmpty {
                        Text("Cerca una stazione, per esempio \"Cervinia\" o \"Val Gardena\", e scarica le sue piste.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.areas) { area in
                        NavigationLink {
                            AreaMapView(area: area)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(area.name).font(.headline)
                                Text("\(area.pistes) piste · \(area.lifts) impianti · \(area.downloadedAt.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption).foregroundStyle(.secondary)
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

/// Conferma del download: anteprima dell'area e scelta del raggio.
struct DownloadSheet: View {
    let place: PendingPlace
    @EnvironmentObject private var store: AreaStore
    @Environment(\.dismiss) private var dismiss

    @State private var radiusKm = 10.0
    @State private var position: MapCameraPosition = .automatic
    @State private var downloading = false
    @State private var errorText: String?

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
                .frame(height: 280)
                .clipShape(RoundedRectangle(cornerRadius: 12))

                Picker("Raggio", selection: $radiusKm) {
                    Text("5 km").tag(5.0)
                    Text("10 km").tag(10.0)
                    Text("20 km").tag(20.0)
                }
                .pickerStyle(.segmented)

                Text("Scarica piste e impianti di OpenStreetMap in quest'area. Poi la mappa delle piste funziona anche offline.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)

                if let errorText {
                    Text(errorText).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }

                Button {
                    Task { await download() }
                } label: {
                    if downloading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Label("Scarica", systemImage: "arrow.down.circle").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(downloading)

                Spacer()
            }
            .padding()
            .navigationTitle(place.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            }
            .onAppear { fit() }
            .onChange(of: radiusKm) { _, _ in fit() }
        }
    }

    private var box: PisteService.BBox { PisteService.BBox(center: place.coordinate, radiusKm: radiusKm) }

    private var square: [CLLocationCoordinate2D] {
        [CLLocationCoordinate2D(latitude: box.south, longitude: box.west),
         CLLocationCoordinate2D(latitude: box.south, longitude: box.east),
         CLLocationCoordinate2D(latitude: box.north, longitude: box.east),
         CLLocationCoordinate2D(latitude: box.north, longitude: box.west)]
    }

    private func fit() {
        withAnimation { position = box.cameraPosition(threeD: false) }
    }

    private func download() async {
        downloading = true
        errorText = nil
        defer { downloading = false }
        do {
            _ = try await store.download(name: place.name, subtitle: place.subtitle,
                                         center: place.coordinate, radiusKm: radiusKm)
            dismiss()
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription
                ?? "Download non riuscito: \(error.localizedDescription)"
        }
    }
}

/// Una stazione scaricata in 3D.
struct AreaMapView: View {
    let area: SkiArea
    @EnvironmentObject private var store: AreaStore
    @State private var features: [SkiFeature] = []
    @State private var position: MapCameraPosition = .automatic
    @State private var show3D = true

    var body: some View {
        Map(position: $position) {
            FeatureLines(features: features)
        }
        .mapStyle(show3D ? .hybrid(elevation: .realistic) : .standard(elevation: .flat))
        .mapControls {
            MapCompass()
            MapPitchToggle()
            MapScaleView()
        }
        .safeAreaInset(edge: .bottom) {
            MapLegend(showTrack: false, status: "\(area.pistes) piste · \(area.lifts) impianti")
        }
        .navigationTitle(area.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(show3D ? "2D" : "3D") {
                show3D.toggle()
                position = area.bbox.cameraPosition(threeD: show3D)
            }
        }
        .task {
            features = store.features(for: area)
            position = area.bbox.cameraPosition(threeD: show3D)
        }
    }
}
