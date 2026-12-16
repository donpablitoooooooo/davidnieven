import Foundation

/// Fase dell'attività sciistica. Decide quanto lavora il GPS.
enum SkiPhase: String, Codable {
    case downhill    // in pista: GPS a piena precisione
    case lift        // su un impianto: GPS rado (l'impianto è una retta)
    case stationary  // fermo (coda, rifugio): GPS praticamente spento
    case unknown     // appena partito: trattato come downhill
}

/// Classifica la fase usando soprattutto il barometro (consuma pochissimo),
/// più lo stato "fermo" di CoreMotion e l'ultima velocità GPS nota.
struct PhaseDetector {
    private struct Sample { let t: TimeInterval; let alt: Double }

    // MARK: - Soglie (da tarare sul campo)
    var liftClimb: Double = 0.30      // m/s di salita sostenuta → impianto
    var descend: Double = -0.30       // m/s di discesa → pista
    var flat: Double = 0.08           // |m/s| sotto cui la quota è "ferma"
    var stillSpeed: Double = 0.7      // m/s GPS sotto cui sei fermo
    var window: TimeInterval = 20     // finestra della regressione sulla quota
    /// Quanto deve durare una nuova fase prima di essere accettata.
    /// La discesa si conferma in fretta per non perdere l'inizio della pista.
    var confirmTime: [SkiPhase: TimeInterval] = [.downhill: 4, .lift: 25, .stationary: 60]

    // MARK: - Input esterni
    var isDeviceStill = false         // da CMMotionActivity
    var lastGPSSpeed: Double = -1     // m/s, -1 = sconosciuta

    // MARK: - Stato
    private(set) var phase: SkiPhase = .unknown
    private(set) var lastVerticalSpeed: Double = 0
    private var samples: [Sample] = []
    private var candidate: SkiPhase = .unknown
    private var candidateSince: TimeInterval = 0

    /// Da chiamare a ogni campione del barometro (~1 Hz).
    /// Restituisce la nuova fase solo quando cambia.
    mutating func addAltitude(_ alt: Double, at t: TimeInterval) -> SkiPhase? {
        samples.append(Sample(t: t, alt: alt))
        samples.removeAll { t - $0.t > window }
        guard let vs = verticalSpeed() else { return nil }
        lastVerticalSpeed = vs
        return update(classify(vs: vs), at: t)
    }

    private func classify(vs: Double) -> SkiPhase {
        // Eri fermo e ti sei mosso: risveglia subito il GPS.
        // Se in realtà sei su un impianto, il barometro lo riclassifica.
        if phase == .stationary && !isDeviceStill && vs <= liftClimb { return .downhill }

        if vs > liftClimb { return .lift }
        if vs < descend { return .downhill }

        let slow = lastGPSSpeed < 0 || lastGPSSpeed < stillSpeed
        if abs(vs) < flat && isDeviceStill && slow { return .stationary }

        // Tratti in piano (stradine, falsopiani): se ti muovi resta com'eri.
        if lastGPSSpeed > 2 { return phase == .lift ? .lift : .downhill }
        return phase
    }

    private mutating func update(_ raw: SkiPhase, at t: TimeInterval) -> SkiPhase? {
        if raw == phase { candidate = phase; return nil }
        // Uscire da "fermo" o da "sconosciuto" è immediato.
        if phase == .stationary || phase == .unknown {
            phase = raw; candidate = raw
            return raw
        }
        if raw != candidate { candidate = raw; candidateSince = t }
        if t - candidateSince >= (confirmTime[raw] ?? 10) {
            phase = raw
            return raw
        }
        return nil
    }

    /// Pendenza (m/s) della retta di regressione sulla quota nella finestra.
    private func verticalSpeed() -> Double? {
        guard let first = samples.first, let last = samples.last,
              last.t - first.t >= 8 else { return nil }
        let n = Double(samples.count)
        let mt = samples.reduce(0) { $0 + $1.t } / n
        let ma = samples.reduce(0) { $0 + $1.alt } / n
        var num = 0.0, den = 0.0
        for s in samples {
            let dt = s.t - mt
            num += dt * (s.alt - ma)
            den += dt * dt
        }
        return den > 0 ? num / den : nil
    }
}
