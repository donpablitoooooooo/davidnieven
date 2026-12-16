import Foundation

/// Ritaglio delle geometrie OSM al rettangolo dell'area scaricata.
/// Overpass restituisce per intero ogni via che tocca il rettangolo (un bosco o una pista lunghi
/// possono uscire di chilometri): senza ritaglio la mappa mostrerebbe molto più dell'area scelta.
enum Clip {
    typealias BBox = PisteService.BBox

    /// I tratti della linea dentro il rettangolo. Ogni tratto arriva fino al bordo.
    static func line(_ pts: [Coord], to b: BBox) -> [[Coord]] {
        var out: [[Coord]] = []
        var run: [Coord] = []
        for i in pts.indices {
            let p = pts[i]
            if b.contains(p) {
                if run.isEmpty, i > 0 { run.append(edge(inside: p, outside: pts[i - 1], b)) }
                run.append(p)
            } else if !run.isEmpty {
                run.append(edge(inside: pts[i - 1], outside: p, b))
                out.append(run)
                run = []
            }
        }
        if !run.isEmpty { out.append(run) }
        return out.filter { $0.count > 1 }
    }

    /// Poligono (anello chiuso) ritagliato al rettangolo, con Sutherland–Hodgman. `nil` se resta fuori.
    static func ring(_ ring: [Coord], to b: BBox) -> [Coord]? {
        if ring.allSatisfy(b.contains) { return ring }
        var poly = Array(ring.dropLast())   // senza il punto di chiusura
        let edges: [(Coord) -> Bool] = [
            { $0.lat >= b.south }, { $0.lat <= b.north }, { $0.lon >= b.west }, { $0.lon <= b.east }
        ]
        let cuts: [(Coord, Coord) -> Coord] = [
            { cross($0, $1, lat: b.south) }, { cross($0, $1, lat: b.north) },
            { cross($0, $1, lon: b.west) }, { cross($0, $1, lon: b.east) }
        ]
        for (inside, cut) in zip(edges, cuts) {
            guard let last = poly.last else { return nil }
            var next: [Coord] = []
            var prev = last
            for cur in poly {
                if inside(cur) {
                    if !inside(prev) { next.append(cut(prev, cur)) }
                    next.append(cur)
                } else if inside(prev) {
                    next.append(cut(prev, cur))
                }
                prev = cur
            }
            poly = next
        }
        guard poly.count >= 3, let first = poly.first else { return nil }
        return poly + [first]
    }

    /// Punto in cui il segmento da `a` (dentro) a `c` (fuori) attraversa il bordo.
    private static func edge(inside a: Coord, outside c: Coord, _ b: BBox) -> Coord {
        var t = 1.0
        if c.lat > b.north { t = min(t, (b.north - a.lat) / (c.lat - a.lat)) }
        if c.lat < b.south { t = min(t, (b.south - a.lat) / (c.lat - a.lat)) }
        if c.lon > b.east { t = min(t, (b.east - a.lon) / (c.lon - a.lon)) }
        if c.lon < b.west { t = min(t, (b.west - a.lon) / (c.lon - a.lon)) }
        return Coord(lat: a.lat + (c.lat - a.lat) * t, lon: a.lon + (c.lon - a.lon) * t)
    }

    private static func cross(_ a: Coord, _ c: Coord, lat: Double) -> Coord {
        let t = (lat - a.lat) / (c.lat - a.lat)
        return Coord(lat: lat, lon: a.lon + (c.lon - a.lon) * t)
    }

    private static func cross(_ a: Coord, _ c: Coord, lon: Double) -> Coord {
        let t = (lon - a.lon) / (c.lon - a.lon)
        return Coord(lat: a.lat + (c.lat - a.lat) * t, lon: lon)
    }
}

extension PisteService.BBox {
    func contains(_ c: Coord) -> Bool {
        c.lat >= south && c.lat <= north && c.lon >= west && c.lon <= east
    }

    /// Il rettangolo che contiene entrambi.
    func union(_ o: PisteService.BBox) -> PisteService.BBox {
        PisteService.BBox(south: min(south, o.south), west: min(west, o.west),
                          north: max(north, o.north), east: max(east, o.east))
    }

    /// Vero se questo rettangolo sta dentro `o`, a meno di `tolerance` gradi.
    func within(_ o: PisteService.BBox, tolerance: Double = 0) -> Bool {
        south >= o.south - tolerance && west >= o.west - tolerance &&
            north <= o.north + tolerance && east <= o.east + tolerance
    }

    /// La parte in comune tra due rettangoli.
    func intersection(_ o: PisteService.BBox) -> PisteService.BBox? {
        let s = max(south, o.south), n = min(north, o.north)
        let w = max(west, o.west), e = min(east, o.east)
        return s < n && w < e ? PisteService.BBox(south: s, west: w, north: n, east: e) : nil
    }
}

extension PisteService.OSMData {
    /// Tutto ritagliato al rettangolo: piste e impianti spezzati al bordo, poligoni tagliati, etichette filtrate.
    func clipped(to b: PisteService.BBox) -> PisteService.OSMData {
        var out = PisteService.OSMData()
        out.features = features.flatMap { f in
            Clip.line(f.coords, to: b).map { part in
                SkiFeature(id: f.id, kind: f.kind, name: f.name, difficulty: f.difficulty,
                           liftType: f.liftType, coords: part)
            }
        }
        out.land = land.compactMap { l in Clip.ring(l.ring, to: b).map { LandFeature(kind: l.kind, ring: $0) } }
        out.labels = labels.filter { b.contains($0.coord) }
        return out
    }
}
