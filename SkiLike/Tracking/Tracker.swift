import Foundation
import CoreLocation
import CoreMotion
import Combine
import UserNotifications

/// Tracker con campionamento adattivo:
/// - in pista: GPS preciso, un punto ogni ~5 m
/// - su impianto: GPS rado (100 m di precisione, un punto ogni ~60 m)
/// - fermo: precisione 3 km → iOS spegne di fatto il chip GPS,
///   ma il servizio resta attivo e l'app non viene sospesa
///
/// Nota iOS: non si possono fermare le location updates in background
/// e poi farle ripartire da soli. Per questo da fermi abbassiamo la
/// precisione invece di chiamare stopUpdatingLocation().
@MainActor
final class Tracker: NSObject, ObservableObject {
    @Published private(set) var isTracking = false
    @Published private(set) var phase: SkiPhase = .unknown
    @Published private(set) var pointCount = 0
    @Published private(set) var verticalSpeed: Double = 0
    @Published private(set) var lastFinishedSession: Int64?
    @Published private(set) var lastSummary: DaySummary?
    @Published private(set) var lastSummarySession: Int64?
    @Published var lastError: String?

    private let locationManager = CLLocationManager()
    private let altimeter = CMAltimeter()
    private let activityManager = CMMotionActivityManager()
    private let store: TrackStore

    private var detector = PhaseDetector()
    private var sessionId: Int64?
    private var pending: [TrackPoint] = []
    private var pendingBaro: [BaroSample] = []
    private var lastBaroSaved: TimeInterval = -.infinity
    private var startRequested = false
    private var sessionStart: Date?
    private var stationarySince: Date?

    // Chiusura automatica della giornata
    var autoEndAfterStill: TimeInterval = 60 * 60  // fermo da un'ora (o il doppio, a qualunque ora)…
    var autoEndEarliestHour = 15                   // …con la sosta iniziata dopo le 15
    var hardStopHour = 20                          // comunque alle 20

    // Dimensione dei blocchi di scrittura su disco
    private let pointBatch = 30
    private let baroBatch = 60
    private let baroEvery: TimeInterval = 5  // salva un campione barometrico ogni 5 s

    init(store: TrackStore) {
        self.store = store
        super.init()
        locationManager.delegate = self
    }

    static func makeDefault() -> Tracker {
        do {
            let t = Tracker(store: try TrackStore())
            t.loadLastSummary()
            return t
        } catch { fatalError("Impossibile aprire il database: \(error)") }
    }

    /// All'avvio dell'app ricarica il verdetto dell'ultima giornata chiusa.
    func loadLastSummary() {
        guard let id = try? store.lastFinishedSessionId() else { return }
        lastSummary = try? makeSummary(session: id)
        lastSummarySession = id
    }

    /// I punti GPS di una giornata (per la mappa).
    func points(session id: Int64) -> [TrackPoint] {
        (try? store.points(session: id)) ?? []
    }

    private func makeSummary(session id: Int64) throws -> DaySummary? {
        DayAnalyzer.analyze(points: try store.points(session: id), baro: try store.baro(session: id))
    }

    // MARK: - Start / Stop

    func start() {
        guard !isTracking else { return }
        switch locationManager.authorizationStatus {
        case .notDetermined:
            startRequested = true
            locationManager.requestWhenInUseAuthorization()
            return
        case .authorizedWhenInUse, .authorizedAlways:
            break
        default:
            lastError = "Permesso di localizzazione negato. Abilitalo nelle Impostazioni."
            return
        }

        let now = Date()
        do { sessionId = try store.beginSession(start: now) }
        catch { lastError = "DB: \(error)"; return }
        sessionStart = now
        stationarySince = nil
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        detector = PhaseDetector()
        phase = .unknown
        pointCount = 0
        pending.removeAll()
        pendingBaro.removeAll()
        lastBaroSaved = -.infinity

        locationManager.activityType = .fitness
        locationManager.allowsBackgroundLocationUpdates = true   // serve UIBackgroundModes = location
        locationManager.pausesLocationUpdatesAutomatically = false // se iOS mette in pausa, in background non riparte
        locationManager.showsBackgroundLocationIndicator = true
        applyMode(.unknown)
        locationManager.startUpdatingLocation()

        startAltimeter()
        startActivity()
        isTracking = true
    }

    /// Chiude la giornata e calcola il verdetto.
    func stop() { finishDay(automatic: false) }

    private func finishDay(automatic: Bool) {
        guard isTracking else { return }
        locationManager.stopUpdatingLocation()
        altimeter.stopRelativeAltitudeUpdates()
        activityManager.stopActivityUpdates()
        flush()
        if let sid = sessionId {
            try? store.endSession(sid, end: Date())
            lastSummarySession = sid
            do { lastSummary = try makeSummary(session: sid) }
            catch { lastError = "Analisi: \(error)" }
            if automatic, let s = lastSummary { notifyVerdict(s) }
            lastFinishedSession = sid
        }
        sessionId = nil
        sessionStart = nil
        stationarySince = nil
        isTracking = false
    }

    // MARK: - Fine giornata automatica

    private func checkAutoEnd() {
        guard isTracking, let started = sessionStart else { return }
        let now = Date()
        let cal = Calendar.current
        // Ora limite del giorno in cui è iniziata la sessione (solo se iniziata prima)
        if let deadline = cal.date(bySettingHour: hardStopHour, minute: 0, second: 0, of: started),
           started < deadline, now >= deadline {
            finishDay(automatic: true)
            return
        }
        // Fermo da un'ora, con la sosta iniziata dopo le 15 (così un pranzo lungo
        // non chiude la giornata), oppure fermo da due ore a qualunque ora.
        if let since = stationarySince {
            let still = now.timeIntervalSince(since)
            let lateStop = cal.component(.hour, from: since) >= autoEndEarliestHour
            if (lateStop && still >= autoEndAfterStill) || still >= 2 * autoEndAfterStill {
                finishDay(automatic: true)
            }
        }
    }

    private func notifyVerdict(_ s: DaySummary) {
        let content = UNMutableNotificationContent()
        content.title = "\(s.verdict.emoji) \(s.verdict.title)"
        content.body = "\(s.verdict.score)/100 · \(s.runs) discese · \(Int(s.verticalDown)) m di dislivello. \(s.verdict.comment)"
        content.sound = .default
        let request = UNNotificationRequest(identifier: "verdict-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Scrive su disco quello che è in memoria. Chiamalo anche quando l'app va in background.
    func flush() {
        guard let sid = sessionId else { return }
        do {
            try store.insert(points: pending, baro: pendingBaro, sessionId: sid)
            pending.removeAll(keepingCapacity: true)
            pendingBaro.removeAll(keepingCapacity: true)
        } catch {
            lastError = "DB: \(error)"
        }
    }

    func exportGPX(session id: Int64) throws -> URL {
        let pts = try store.points(session: id)
        return try GPXExporter.write(points: pts, name: "Sciata \(id)")
    }

    // MARK: - Modalità GPS

    private func applyMode(_ p: SkiPhase) {
        switch p {
        case .downhill, .unknown:
            locationManager.desiredAccuracy = kCLLocationAccuracyBest
            locationManager.distanceFilter = 5
        case .lift:
            locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            locationManager.distanceFilter = 60
        case .stationary:
            locationManager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
            locationManager.distanceFilter = 500
        }
    }

    private func maxAccuracy(for p: SkiPhase) -> Double {
        switch p {
        case .downhill, .unknown: return 30
        case .lift: return 150
        case .stationary: return 5000
        }
    }

    private func phaseChanged(to p: SkiPhase) {
        phase = p
        applyMode(p)
        stationarySince = (p == .stationary) ? Date() : nil
        if p == .stationary { detector.lastGPSSpeed = -1 } // da fermi la velocità GPS non si aggiorna
    }

    // MARK: - Sensori a basso consumo

    private func startAltimeter() {
        guard CMAltimeter.isRelativeAltitudeAvailable() else {
            lastError = "Barometro non disponibile: classificazione delle fasi disattivata."
            return
        }
        altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
            guard let data else { return }
            let t = data.timestamp
            let rel = data.relativeAltitude.doubleValue
            let kpa = data.pressure.doubleValue
            MainActor.assumeIsolated {
                self?.handleAltitude(t: t, rel: rel, kPa: kpa)
            }
        }
    }

    private func handleAltitude(t: TimeInterval, rel: Double, kPa: Double) {
        guard isTracking else { return }
        if let newPhase = detector.addAltitude(rel, at: t) {
            phaseChanged(to: newPhase)
        }
        verticalSpeed = detector.lastVerticalSpeed

        if t - lastBaroSaved >= baroEvery {
            lastBaroSaved = t
            pendingBaro.append(BaroSample(time: Date(), relativeAltitude: rel, pressureKPa: kPa))
            if pendingBaro.count >= baroBatch { flush() }
        }
        checkAutoEnd()
    }

    private func startActivity() {
        guard CMMotionActivityManager.isActivityAvailable() else { return }
        activityManager.startActivityUpdates(to: .main) { [weak self] activity in
            guard let activity else { return }
            let still = activity.stationary && activity.confidence != .low
            MainActor.assumeIsolated {
                self?.detector.isDeviceStill = still
            }
        }
    }

    // MARK: - Punti GPS

    fileprivate func handle(_ locations: [CLLocation]) {
        guard isTracking else { return }
        let limit = maxAccuracy(for: phase)
        for loc in locations {
            guard loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= limit else { continue }
            if loc.speed >= 0 { detector.lastGPSSpeed = loc.speed }
            // La fase salvata può essere in ritardo di qualche secondo (conferma):
            // la segmentazione definitiva si fa a posteriori.
            pending.append(TrackPoint(
                time: loc.timestamp,
                latitude: loc.coordinate.latitude,
                longitude: loc.coordinate.longitude,
                gpsAltitude: loc.altitude,
                horizontalAccuracy: loc.horizontalAccuracy,
                verticalAccuracy: loc.verticalAccuracy,
                speed: loc.speed,
                course: loc.course,
                phase: phase))
            pointCount += 1
        }
        if pending.count >= pointBatch { flush() }
    }

    fileprivate func authorizationChanged() {
        let s = locationManager.authorizationStatus
        if startRequested, s == .authorizedWhenInUse || s == .authorizedAlways {
            startRequested = false
            start()
        } else if s == .denied || s == .restricted {
            startRequested = false
            lastError = "Permesso di localizzazione negato."
        }
    }
}

extension Tracker: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { self.handle(locations) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { self.authorizationChanged() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let msg = error.localizedDescription
        MainActor.assumeIsolated {
            // kCLErrorLocationUnknown è normale (nessun fix momentaneo): ignoralo
            if (error as? CLError)?.code != .locationUnknown { self.lastError = msg }
        }
    }
}
