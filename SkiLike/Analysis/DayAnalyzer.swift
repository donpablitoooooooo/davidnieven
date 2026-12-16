import Foundation

/// Il verdetto di fine giornata.
struct Verdict: Codable, Equatable {
    let score: Int        // 0–100
    let title: String
    let emoji: String
    let comment: String
}

/// Le statistiche della giornata, calcolate a sessione chiusa.
struct DaySummary: Codable {
    let start: Date
    let end: Date
    let runs: Int
    let lifts: Int
    let verticalDown: Double      // m scesi (barometro)
    let verticalUp: Double        // m saliti
    let skiDistance: Double       // m percorsi in discesa
    let maxSpeedKmh: Double
    let avgRunSpeedKmh: Double
    let skiTime: TimeInterval
    let liftTime: TimeInterval
    let stoppedTime: TimeInterval
    let longestRunDrop: Double    // m di dislivello della discesa più lunga
    let verdict: Verdict
}

/// Analisi a posteriori: logica pura, testabile senza telefono.
enum DayAnalyzer {
    static let minRunDuration: TimeInterval = 30   // sotto, non è una discesa
    static let minRunDrop: Double = 30             // m
    static let minLiftClimb: Double = 40           // m
    static let maxGapInSegment: TimeInterval = 60  // buco oltre cui il tempo conta come "fermo"

    struct Segment {
        let phase: SkiPhase
        var points: [TrackPoint]
    }

    static func analyze(points: [TrackPoint], baro: [BaroSample]) -> DaySummary? {
        let times = [points.first?.time, points.last?.time, baro.first?.time, baro.last?.time].compactMap { $0 }
        guard let start = times.min(), let end = times.max(), end > start else { return nil }

        let segs = segments(points)
        var runs = 0, lifts = 0
        var skiTime: TimeInterval = 0, liftTime: TimeInterval = 0
        var skiDistance = 0.0, longestDrop = 0.0, maxSpeed = 0.0

        for (i, seg) in segs.enumerated() {
            guard let first = seg.points.first, let last = seg.points.last else { continue }
            var segEnd = last.time
            if i + 1 < segs.count, let nextStart = segs[i + 1].points.first?.time,
               nextStart.timeIntervalSince(last.time) <= maxGapInSegment {
                segEnd = nextStart
            }
            let duration = segEnd.timeIntervalSince(first.time)
            let delta = altitudeChange(seg, from: first.time, to: segEnd, baro: baro)

            switch seg.phase {
            case .downhill:
                guard duration >= minRunDuration, -delta >= minRunDrop else { continue }
                runs += 1
                skiTime += duration
                skiDistance += distance(seg.points)
                longestDrop = max(longestDrop, -delta)
                maxSpeed = max(maxSpeed, robustMaxSpeedKmh(seg.points))
            case .lift:
                liftTime += duration
                if delta >= minLiftClimb { lifts += 1 }
            case .stationary, .unknown:
                break
            }
        }

        let v = baro.isEmpty
            ? vertical(points.map(\.gpsAltitude), hysteresis: 5)
            : vertical(baro.map(\.relativeAltitude), hysteresis: 2)
        let total = end.timeIntervalSince(start)
        let stopped = max(0, total - skiTime - liftTime)
        let avg = skiTime > 0 ? skiDistance / skiTime * 3.6 : 0

        let verdict = VerdictMaker.verdict(verticalDown: v.down, runs: runs, skiTime: skiTime,
                                           liftTime: liftTime, stoppedTime: stopped, maxSpeedKmh: maxSpeed)
        return DaySummary(start: start, end: end, runs: runs, lifts: lifts,
                          verticalDown: v.down, verticalUp: v.up, skiDistance: skiDistance,
                          maxSpeedKmh: maxSpeed, avgRunSpeedKmh: avg,
                          skiTime: skiTime, liftTime: liftTime, stoppedTime: stopped,
                          longestRunDrop: longestDrop, verdict: verdict)
    }

    // MARK: - Pezzi

    /// Raggruppa i punti consecutivi con la stessa fase. "unknown" conta come discesa.
    static func segments(_ points: [TrackPoint]) -> [Segment] {
        var out: [Segment] = []
        for p in points {
            let ph: SkiPhase = p.phase == .unknown ? .downhill : p.phase
            if let lastPhase = out.last?.phase, lastPhase == ph {
                out[out.count - 1].points.append(p)
            } else {
                out.append(Segment(phase: ph, points: [p]))
            }
        }
        return out
    }

    /// Dislivello (fine − inizio) del segmento: barometro se c'è, altrimenti GPS.
    static func altitudeChange(_ seg: Segment, from: Date, to: Date, baro: [BaroSample]) -> Double {
        if let a = baroAltitude(at: from, baro), let b = baroAltitude(at: to, baro) { return b - a }
        guard let f = seg.points.first, let l = seg.points.last else { return 0 }
        return l.gpsAltitude - f.gpsAltitude
    }

    /// Campione barometrico più vicino nel tempo (baro ordinato per tempo).
    static func baroAltitude(at t: Date, _ baro: [BaroSample]) -> Double? {
        guard !baro.isEmpty else { return nil }
        var lo = 0, hi = baro.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if baro[mid].time < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(baro[lo - 1].time.timeIntervalSince(t)) < abs(baro[lo].time.timeIntervalSince(t)) {
            lo -= 1
        }
        return baro[lo].relativeAltitude
    }

    /// Somma di salite e discese con isteresi, per ignorare il rumore del sensore.
    static func vertical(_ alts: [Double], hysteresis h: Double) -> (down: Double, up: Double) {
        guard var ref = alts.first else { return (0, 0) }
        var down = 0.0, up = 0.0
        for a in alts.dropFirst() {
            if a < ref - h { down += ref - a; ref = a }
            else if a > ref + h { up += a - ref; ref = a }
        }
        return (down, up)
    }

    static func distance(_ pts: [TrackPoint]) -> Double {
        let good = pts.filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 25 }
        var d = 0.0
        for (a, b) in zip(good, good.dropFirst()) { d += haversine(a, b) }
        return d
    }

    static func haversine(_ a: TrackPoint, _ b: TrackPoint) -> Double {
        let r = 6_371_000.0
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, h.squareRoot()))
    }

    /// Velocità massima "robusta": il massimo del minimo su 3 campioni consecutivi,
    /// così un singolo picco sbagliato del GPS non conta. Scarta valori > 120 km/h.
    static func robustMaxSpeedKmh(_ pts: [TrackPoint]) -> Double {
        let s = pts.filter { $0.speed >= 0 && $0.speed <= 33.3 && $0.horizontalAccuracy <= 20 }.map(\.speed)
        guard s.count >= 3 else { return (s.min() ?? 0) * 3.6 }
        var best = 0.0
        for i in 1..<(s.count - 1) { best = max(best, min(s[i - 1], s[i], s[i + 1])) }
        return best * 3.6
    }
}

/// Punteggio e frase del verdetto.
enum VerdictMaker {
    // Riferimenti per il punteggio pieno di ogni voce (da tarare)
    static let fullVertical = 8000.0    // m di dislivello in discesa
    static let fullRuns = 20.0          // discese
    static let fullEfficiency = 0.35    // quota del tempo passata in discesa
    static let fullSpeed = 80.0         // km/h

    static func verdict(verticalDown: Double, runs: Int, skiTime: TimeInterval,
                        liftTime: TimeInterval, stoppedTime: TimeInterval, maxSpeedKmh: Double) -> Verdict {
        let total = skiTime + liftTime + stoppedTime
        let efficiency = total > 0 ? skiTime / total : 0
        let raw = min(verticalDown / fullVertical, 1) * 40
                + min(Double(runs) / fullRuns, 1) * 20
                + min(efficiency / fullEfficiency, 1) * 20
                + min(maxSpeedKmh / fullSpeed, 1) * 20
        let score = Int(raw.rounded())

        let (title, emoji): (String, String)
        switch score {
        case 85...: (title, emoji) = ("Leggenda della neve", "🏆")
        case 70..<85: (title, emoji) = ("Giornata da campione", "🥇")
        case 50..<70: (title, emoji) = ("Bella sciata", "⛷️")
        case 30..<50: (title, emoji) = ("Giornata tranquilla", "🙂")
        default: (title, emoji) = ("Più rifugio che piste", "☕️")
        }

        let comment: String
        let meters = Int(verticalDown.rounded())
        if runs == 0 {
            comment = "Nessuna discesa registrata. Giornata di relax?"
        } else if total > 0, stoppedTime / total > 0.5 {
            comment = "Più tempo fermo che sugli sci: il rifugio ringrazia."
        } else if maxSpeedKmh >= fullSpeed {
            comment = "Punta a \(Int(maxSpeedKmh)) km/h: velocità da Coppa del Mondo."
        } else if verticalDown >= fullVertical {
            comment = "\(meters) m di dislivello: gambe d'acciaio."
        } else if efficiency >= fullEfficiency {
            comment = "Poche pause, tanta neve: \(runs) discese."
        } else {
            comment = "\(runs) discese e \(meters) m di dislivello."
        }
        return Verdict(score: score, title: title, emoji: emoji, comment: comment)
    }
}
