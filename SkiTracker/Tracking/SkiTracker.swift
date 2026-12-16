import Foundation
import CoreLocation
import CoreMotion
import Combine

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
final class SkiTracker: NSObject, ObservableObject {
    @Published private(set) var isTracking = false
    @Published private(set) var phase: SkiPhase = .unknown
    @Published private(set) var pointCount = 0
    @Published private(set) var verticalSpeed: Double = 0
    @Published private(set) var lastFinishedSession: Int64?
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

    // Dimensione dei blocchi di scrittura su disco
    private let pointBatch = 30
    private let baroBatch = 60
    private let baroEvery: TimeInterval = 5  // salva un campione barometrico ogni 5 s

    init(store: TrackStore) {
        self.store = store
        super.init()
        locationManager.delegate = self
    }

    static func makeDefault() -> SkiTracker {
        do { return SkiTracker(store: try TrackStore()) }
        catch { fatalError("Impossibile aprire il database: \(error)") }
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

        do { sessionId = try store.beginSession(start: Date()) }
        catch { lastError = "DB: \(error)"; return }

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

    func stop() {
        guard isTracking else { return }
        locationManager.stopUpdatingLocation()
        altimeter.stopRelativeAltitudeUpdates()
        activityManager.stopActivityUpdates()
        flush()
        if let sid = sessionId {
            try? store.endSession(sid, end: Date())
            lastFinishedSession = sid
        }
        sessionId = nil
        isTracking = false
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

extension SkiTracker: CLLocationManagerDelegate {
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
