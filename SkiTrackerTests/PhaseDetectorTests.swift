import XCTest
@testable import SkiTracker

/// Il rilevatore di fasi è logica pura: si testa simulando
/// i campioni del barometro a 1 Hz, senza telefono.
final class PhaseDetectorTests: XCTestCase {

    private var d = PhaseDetector()
    private var t: TimeInterval = 0
    private var alt: Double = 0

    override func setUp() {
        d = PhaseDetector()
        t = 0
        alt = 0
    }

    /// Avanza di `seconds` secondi con velocità verticale `vs` (m/s).
    private func feed(seconds: Int, vs: Double) {
        for _ in 0..<seconds {
            t += 1
            alt += vs
            _ = d.addAltitude(alt, at: t)
        }
    }

    func testDescentIsDownhill() {
        feed(seconds: 15, vs: -1.0)
        XCTAssertEqual(d.phase, .downhill)
    }

    func testSteadyClimbBecomesLiftAfterConfirmation() {
        feed(seconds: 15, vs: -1.0)
        feed(seconds: 10, vs: 1.5)
        XCTAssertEqual(d.phase, .downhill, "la salita deve durare prima di diventare impianto")
        feed(seconds: 40, vs: 1.5)
        XCTAssertEqual(d.phase, .lift)
    }

    func testStandingStillBecomesStationary() {
        feed(seconds: 15, vs: -1.0)
        d.isDeviceStill = true
        d.lastGPSSpeed = 0
        feed(seconds: 100, vs: 0)
        XCTAssertEqual(d.phase, .stationary)
    }

    func testMovingAgainLeavesStationaryImmediately() {
        testStandingStillBecomesStationary()
        d.isDeviceStill = false
        feed(seconds: 1, vs: 0)
        XCTAssertEqual(d.phase, .downhill)
    }

    func testStoppedChairliftThenRestartIsLift() {
        // seggiovia che si ferma e riparte: da fermo si torna subito a impianto
        testStandingStillBecomesStationary()
        feed(seconds: 25, vs: 1.5)
        XCTAssertEqual(d.phase, .lift)
    }

    func testNoPhaseBeforeEnoughSamples() {
        feed(seconds: 5, vs: -1.0)
        XCTAssertEqual(d.phase, .unknown)
    }
}
