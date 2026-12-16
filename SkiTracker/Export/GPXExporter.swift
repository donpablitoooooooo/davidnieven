import Foundation

/// Esporta la sessione in GPX: una <trk> per ogni discesa o risalita,
/// con <type> downhill/lift. I tratti da fermo vengono saltati.
enum GPXExporter {
    static func gpx(points: [TrackPoint], name: String) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="SkiTracker" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata><name>\(escape(name))</name></metadata>

        """

        var current: SkiPhase?
        var runs = 0, lifts = 0

        func close() { if current != nil { out += "    </trkseg>\n  </trk>\n" } }

        for p in points where p.phase != .stationary {
            let phase: SkiPhase = (p.phase == .unknown) ? .downhill : p.phase
            if phase != current {
                close()
                current = phase
                let label: String
                if phase == .lift { lifts += 1; label = "Risalita \(lifts)" }
                else { runs += 1; label = "Discesa \(runs)" }
                out += "  <trk>\n    <name>\(label)</name>\n    <type>\(phase.rawValue)</type>\n    <trkseg>\n"
            }
            out += String(format: "      <trkpt lat=\"%.7f\" lon=\"%.7f\">", p.latitude, p.longitude)
            out += String(format: "<ele>%.1f</ele>", p.gpsAltitude)
            out += "<time>\(iso.string(from: p.time))</time></trkpt>\n"
        }
        close()
        out += "</gpx>\n"
        return out
    }

    static func write(points: [TrackPoint], name: String) throws -> URL {
        let safe = name.replacingOccurrences(of: " ", with: "_")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).gpx")
        try gpx(points: points, name: name).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
    }
}
