import Foundation
import CoreLocation

/// Una pista o un impianto preso da OpenStreetMap.
struct SkiFeature: Codable, Identifiable {
    enum Kind: String, Codable { case piste, lift }

    let id: Int64
    let kind: Kind
    let name: String?
    let difficulty: String?   // piste:difficulty (novice, easy, intermediate, advanced, expert, freeride)
    var liftType: String? = nil  // aerialway (chair_lift, gondola, drag_lift…)
    let coords: [Coord]

    var coordinates: [CLLocationCoordinate2D] {
        coords.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
    }
}

/// Cima o paese, per le etichette.
struct LabelFeature {
    enum Kind: String { case peak, place }
    let kind: Kind
    let name: String
    let ele: Int?        // cime: quota in metri
    let rank: String?    // paesi: town, village, hamlet
    let coord: Coord
}

/// Bosco, ghiacciaio, acqua o roccia, come poligoni.
struct LandFeature {
    enum Kind: String { case forest, glacier, water, rock }
    let kind: Kind
    let ring: [Coord]   // anello chiuso
}

struct Coord: Codable, Equatable {
    let lat: Double
    let lon: Double
}

/// Dati OSM tramite l'API pubblica Overpass (gratuita). Si usa solo al momento del download.
enum PisteService {
    /// Server Overpass pubblici, provati in ordine: il principale è spesso sovraccarico.
    static let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.private.coffee/api/interpreter",
        "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter"
].compactMap(URL.init(string:))

    enum OverpassError: LocalizedError {
        case http(status: Int, host: String)
        case incomplete(host: String)
        case badResponse(host: String, body: String)
        case allFailed([String])
        case block(index: Int, total: Int, reason: String)
        var errorDescription: String? {
            switch self {
            case let .block(index, total, reason):
                return total > 1 ? "Blocco \(index) di \(total): \(reason)" : reason
            case let .badResponse(host, body):
                return "OpenStreetMap (\(host)) ha mandato una pagina di errore: «\(body)»"
            case let .allFailed(reasons):
                return "Nessun server OpenStreetMap ha risposto bene. " + reasons.joined(separator: " ")
            case let .incomplete(host):
                return "OpenStreetMap (\(host)): l'area è troppo grande per il server. Scegli un raggio più piccolo."
            case let .http(status, host):
                let hint: String
                switch status {
                case 429: hint = "troppe richieste, riprova tra un minuto"
                case 504, 503, 502: hint = "server sovraccarico, riprova più tardi"
                case 400: hint = "richiesta non valida"
                default: hint = "risposta inattesa"
                }
                return "OpenStreetMap (\(host)) ha risposto \(status): \(hint)."
            }
        }
    }

    struct BBox: Equatable {
        let south, west, north, east: Double
        var center: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2)
        }
        var latSpan: Double { north - south }
        var lonSpan: Double { east - west }

        func contains(_ c: CLLocationCoordinate2D) -> Bool {
            c.latitude >= south && c.latitude <= north && c.longitude >= west && c.longitude <= east
        }

        func expanded(by d: Double) -> BBox {
            BBox(south: south - d, west: west - d, north: north + d, east: east + d)
        }
    }

    static func bbox(for points: [TrackPoint], margin: Double = 0.01) -> BBox? {
        guard let f = points.first else { return nil }
        var s = f.latitude, n = f.latitude, w = f.longitude, e = f.longitude
        for p in points {
            s = min(s, p.latitude); n = max(n, p.latitude)
            w = min(w, p.longitude); e = max(e, p.longitude)
        }
        return BBox(south: s - margin, west: w - margin, north: n + margin, east: e + margin)
    }

    /// Piste, impianti e copertura del suolo in un'unica richiesta.
    struct OSMData {
        var features: [SkiFeature] = []
        var land: [LandFeature] = []
        var labels: [LabelFeature] = []
    }

    /// Lato massimo di un blocco (circa 10 km): oltre, i server pubblici rispondono con errori o pagine vuote.
    static let cellLat = 0.1
    static let cellLon = 0.14

    /// L'area divisa in blocchi abbastanza piccoli per Overpass.
    static func cells(_ b: BBox) -> [BBox] {
        let rows = max(1, Int((b.latSpan / cellLat).rounded(.up)))
        let cols = max(1, Int((b.lonSpan / cellLon).rounded(.up)))
        let dLat = b.latSpan / Double(rows), dLon = b.lonSpan / Double(cols)
        return (0..<rows).flatMap { r in
            (0..<cols).map { c in
                BBox(south: b.south + Double(r) * dLat, west: b.west + Double(c) * dLon,
                     north: b.south + Double(r + 1) * dLat, east: b.west + Double(c + 1) * dLon)
            }
        }
    }

    /// Scarica l'area un blocco alla volta. Per ogni blocco due richieste: piste, impianti ed etichette
    /// (indispensabili), poi boschi, ghiacciai, acqua e roccia (la parte pesante: se fallisce si va avanti senza).
    /// Le vie a cavallo di due blocchi arrivano due volte: si tengono una volta sola.
    static func fetchAll(_ b: BBox, includeCore: Bool = true, includeLand: Bool = true,
                         progress: @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> OSMData {
        let blocks = cells(b)
        var out = OSMData()
        var seen = Set<String>()
        for (i, cell) in blocks.enumerated() {
            await progress(i, blocks.count)
            if i > 0 { try? await Task.sleep(nanoseconds: 1_000_000_000) }   // il server principale accetta poche richieste di fila
            let box = String(format: "%.5f,%.5f,%.5f,%.5f", cell.south, cell.west, cell.north, cell.east)
            if includeCore {
            let core: OSMData
            do {
                core = try await run("""
            [out:json][timeout:90];
            (
              way["piste:type"="downhill"](\(box));
              way["aerialway"](\(box));
              node["natural"="peak"]["name"](\(box));
              node["place"~"^(town|village|hamlet)$"]["name"](\(box));
            );
            out geom;
            """)
            } catch {
                throw OverpassError.block(index: i + 1, total: blocks.count,
                                          reason: error.localizedDescription)
            }
            for f in core.features {
                if seen.insert("\(f.kind.rawValue)/\(f.id)").inserted { out.features.append(f) }
            }
            for l in core.labels {
                if seen.insert("label/\(l.name)/\(l.coord.lat)/\(l.coord.lon)").inserted { out.labels.append(l) }
            }
            }

            guard includeLand else { continue }
            if includeCore { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            do {
                let land = try await run("""
                [out:json][timeout:90];
                (
                  way["natural"~"^(wood|glacier|water|bare_rock|scree)$"](\(box));
                  way["landuse"="forest"](\(box));
                  relation["natural"~"^(wood|glacier|water)$"](\(box));
                  relation["landuse"="forest"](\(box));
                );
                out geom;
                """)
                for r in land.land {
                    let key = "land/\(r.kind.rawValue)/\(r.ring.count)/\(r.ring[0].lat)/\(r.ring[0].lon)"
                    if seen.insert(key).inserted { out.land.append(r) }
                }
            } catch {
                print("[overpass] blocco \(i + 1): boschi e ghiacciai non scaricati: \(error.localizedDescription)")
            }
        }
        await progress(blocks.count, blocks.count)
        return out
    }

    /// L'area di un comprensorio partendo da un punto (il risultato della ricerca).
    /// Cerca le piste attorno al punto; se piste e impianti escono dal bordo allarga l'area in quella
    /// direzione e ripete, finché le ha prese tutte o arriva al limite. Scarica solo piste e impianti.
    static func resortBox(around c: CLLocationCoordinate2D,
                          progress: @MainActor (String) -> Void = { _ in }) async throws -> (box: BBox, core: OSMData?) {
        let limit = BBox(center: c, radiusKm: resortMaxRadiusKm)
        var box = BBox(center: c, radiusKm: 4)
        var foundAny = false
        var last: (box: BBox, core: OSMData)?
        for round in 1...5 {
            await progress(round == 1 ? "Cerco le piste del comprensorio…" : "Seguo le piste oltre il bordo (\(round))…")
            let core = try await fetchAll(box, includeLand: false)
            last = (box, core)
            let coords = core.features.flatMap(\.coords)
            guard let cover = BBox.covering(coords, margin: 0.01) else {
                if foundAny || round > 2 { break }
                box = BBox(center: c, radiusKm: round == 1 ? 8 : resortMaxRadiusKm)   // il punto è lontano dalle piste
                continue
            }
            foundAny = true
            // Overpass restituisce le vie per intero: se escono dal rettangolo, il comprensorio continua di là
            if cover.within(box, tolerance: 0.003) { break }
            let grown = box.union(cover).intersection(limit) ?? box
            if grown.within(box) { break }   // già al limite
            box = grown
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        // Piste e impianti dell'area finale, se sono già stati scaricati: non si chiedono di nuovo
        return (box, last?.box == box ? last?.core : nil)
    }

    /// Mezzo lato massimo dell'area di un comprensorio.
    static let resortMaxRadiusKm = 15.0

    /// Esegue una query sui server Overpass, in ordine, finché uno risponde bene.
    private static func run(_ query: String) async throws -> OSMData {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = Data(("data=" + (query.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")).utf8)

        // Due giri su tutti i server: i server pubblici limitano le richieste ravvicinate,
        // quindi tra un giro e l'altro si aspetta un po'.
        var failures: [String: String] = [:]
        for round in 0..<2 {
          if round > 0 { try? await Task.sleep(nanoseconds: 10_000_000_000) }
          for endpoint in endpoints {
            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.timeoutInterval = 120
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("SkiLike/0.1 (iOS app; github.com/donpablitoooooooo/davidnieven)", forHTTPHeaderField: "User-Agent")
            req.httpBody = body
            let host = endpoint.host ?? ""
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    print("[overpass] \(host) → \(status): \(String(decoding: data.prefix(300), as: UTF8.self))")
                    throw OverpassError.http(status: status, host: host)
                }
                // Overpass segnala memoria o tempo esauriti con 200 e un "remark": la risposta è incompleta
                if let remark = (try? JSONDecoder().decode(Remark.self, from: data))?.remark,
                   remark.contains("runtime error") {
                    print("[overpass] \(host) → \(remark)")
                    throw OverpassError.incomplete(host: host)
                }
                // A volte arriva 200 con una pagina HTML o XML di errore al posto del JSON: si prova il server successivo
                do {
                    return try parseAll(data)
                } catch {
                    let text = String(decoding: data.prefix(2000), as: UTF8.self)
                    print("[overpass] \(host) → risposta non JSON: \(text.prefix(300))")
                    throw OverpassError.badResponse(host: host, body: readable(text))
                }
            } catch {
                failures[host] = error.localizedDescription   // prova il server successivo
            }
          }
        }
        throw OverpassError.allFailed(endpoints.compactMap { $0.host }.compactMap { failures[$0] })
    }

    /// Il testo di una pagina di errore HTML, accorciato per il messaggio.
    static func readable(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "(?s)<(style|script)[^>]*>.*?</(style|script)>", with: " ",
                                             options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > 140 ? String(text.prefix(140)) + "…" : text
    }

    private struct Remark: Decodable { let remark: String? }

    // MARK: - Parsing della risposta Overpass (`out geom;`)

    private struct OverpassResponse: Decodable {
        let elements: [Lossy<Element>]   // un elemento strano non deve far fallire tutta la risposta
        struct Element: Decodable {
            let type: String
            let id: Int64
            let tags: [String: String]?
            let lat: Double?
            let lon: Double?
            let geometry: [Coord?]?
            let members: [Member]?
        }
        struct Member: Decodable {
            let type: String
            let role: String?
            let geometry: [Coord?]?
        }
    }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    private static let ignoredLifts: Set<String> = ["goods", "zip_line", "pylon", "station"]

    static func parse(_ data: Data) throws -> [SkiFeature] {
        try parseAll(data).features
    }

    static func parseAll(_ data: Data) throws -> OSMData {
        let response = try JSONDecoder().decode(OverpassResponse.self, from: data)
        var features: [SkiFeature] = []
        var land: [LandFeature] = []
        var labels: [LabelFeature] = []

        for e in response.elements.compactMap(\.value) {
            let tags = e.tags ?? [:]
            let geometry = (e.geometry ?? []).compactMap { $0 }

            if e.type == "node", let lat = e.lat, let lon = e.lon, let name = tags["name"] {
                if tags["natural"] == "peak" {
                    let ele = tags["ele"].flatMap { Double($0.replacingOccurrences(of: ",", with: ".")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.-").inverted)) }
                    labels.append(LabelFeature(kind: .peak, name: name, ele: ele.map { Int($0.rounded()) },
                                               rank: nil, coord: Coord(lat: lat, lon: lon)))
                } else if let place = tags["place"] {
                    labels.append(LabelFeature(kind: .place, name: name, ele: nil, rank: place,
                                               coord: Coord(lat: lat, lon: lon)))
                }
                continue
            }

            if e.type == "way", geometry.count > 1 {
                if tags["piste:type"] == "downhill" {
                    features.append(SkiFeature(id: e.id, kind: .piste, name: tags["piste:name"] ?? tags["name"],
                                               difficulty: tags["piste:difficulty"], coords: geometry))
                    continue
                }
                if let lift = tags["aerialway"], !ignoredLifts.contains(lift) {
                    features.append(SkiFeature(id: e.id, kind: .lift, name: tags["name"], difficulty: nil,
                                               liftType: lift, coords: geometry))
                    continue
                }
            }

            guard let kind = landKind(tags) else { continue }
            if e.type == "way", isClosedRing(geometry) {
                land.append(LandFeature(kind: kind, ring: geometry))
            } else if e.type == "relation" {
                // Multipoligoni: si prendono gli anelli esterni già chiusi in un solo tratto
                for m in e.members ?? [] where m.type == "way" && (m.role ?? "outer") == "outer" {
                    let ring = (m.geometry ?? []).compactMap { $0 }
                    if isClosedRing(ring) { land.append(LandFeature(kind: kind, ring: ring)) }
                }
            }
        }
        return OSMData(features: features, land: land, labels: labels)
    }

    static func landKind(_ tags: [String: String]) -> LandFeature.Kind? {
        if tags["landuse"] == "forest" { return .forest }
        switch tags["natural"] {
        case "wood": return .forest
        case "glacier": return .glacier
        case "water": return .water
        case "bare_rock", "scree": return .rock
        default: return nil
        }
    }

    static func isClosedRing(_ c: [Coord]) -> Bool {
        c.count >= 4 && c.first == c.last
    }
}
