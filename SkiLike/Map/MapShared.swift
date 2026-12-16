import SwiftUI
import MapKit

// Pezzi in comune tra le schermate con mappe.

extension TrackPoint {
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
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

    /// Inquadratura MapKit dall'alto (anteprima prima del download, online).
    var region: MKCoordinateRegion {
        MKCoordinateRegion(center: center,
                           span: MKCoordinateSpan(latitudeDelta: latSpan * 1.2, longitudeDelta: lonSpan * 1.2))
    }
}
