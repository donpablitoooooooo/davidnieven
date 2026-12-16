import Foundation
import MapKit

/// Ricerca di luoghi con l'autocompletamento di Apple (MKLocalSearchCompleter, gratuito).
@MainActor
final class PlaceSearch: NSObject, ObservableObject {
    @Published var query = "" {
        didSet { completer.queryFragment = query }
    }
    @Published private(set) var results: [MKLocalSearchCompletion] = []

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    /// Trasforma un suggerimento in nome + coordinate.
    func resolve(_ completion: MKLocalSearchCompletion) async throws -> (name: String, coordinate: CLLocationCoordinate2D) {
        let response = try await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start()
        guard let item = response.mapItems.first else { throw MKError(.placemarkNotFound) }
        return (item.name ?? completion.title, item.placemark.coordinate)
    }
}

extension PlaceSearch: MKLocalSearchCompleterDelegate {
    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let found = completer.results
        MainActor.assumeIsolated { self.results = found }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated { self.results = [] }
    }
}
