import XCTest
@testable import SkiLike

final class DayAnalyzerTests: XCTestCase {

    /// Giornata sintetica: `n` cicli di seggiovia (300 s, +1 m/s) e discesa (150 s, −2 m/s).
    /// Barometro ogni 5 s, punti GPS ogni 15 s in salita e ogni 2 s in discesa.
    private func makeDay(runs n: Int) -> ([TrackPoint], [BaroSample]) {
        var pts: [TrackPoint] = []
        var baro: [BaroSample] = []
        var t = Date(timeIntervalSince1970: 1_800_000_000)
        var alt = 0.0
        var lat = 46.0

        func point(_ phase: SkiPhase, speed: Double, hacc: Double) {
            pts.append(TrackPoint(time: t, latitude: lat, longitude: 10, gpsAltitude: 1500 + alt,
                                  horizontalAccuracy: hacc, verticalAccuracy: 5,
                                  speed: speed, course: 0, phase: phase))
        }

        for _ in 0..<n {
            for s in 0..<300 {
                if s % 5 == 0 { baro.append(BaroSample(time: t, relativeAltitude: alt, pressureKPa: 80)) }
                if s % 15 == 0 { point(.lift, speed: 5, hacc: 50) }
                t += 1; alt += 1; lat += 0.00004
            }
            for s in 0..<150 {
                if s % 5 == 0 { baro.append(BaroSample(time: t, relativeAltitude: alt, pressureKPa: 80)) }
                // velocità 10/12/11 m/s a rotazione: il minimo su 3 campioni è sempre 10
                if s % 2 == 0 { point(.downhill, speed: 10 + Double(s % 3), hacc: 5) }
                t += 1; alt -= 2; lat -= 0.00009
            }
        }
        return (pts, baro)
    }

    func testCountsRunsLiftsAndVertical() throws {
        let (pts, baro) = makeDay(runs: 3)
        let s = try XCTUnwrap(DayAnalyzer.analyze(points: pts, baro: baro))
        XCTAssertEqual(s.runs, 3)
        XCTAssertEqual(s.lifts, 3)
        XCTAssertEqual(s.verticalDown, 890, accuracy: 20)
        XCTAssertEqual(s.maxSpeedKmh, 36, accuracy: 0.1)
        XCTAssertGreaterThan(s.skiDistance, 0)
        XCTAssertGreaterThan(s.liftTime, s.skiTime)
    }

    func testSingleGPSSpikeDoesNotCountAsMaxSpeed() {
        let base = Date()
        let speeds = [10.0, 11, 30, 10, 12]
        let pts = speeds.enumerated().map { i, v in
            TrackPoint(time: base + Double(i), latitude: 46, longitude: 10, gpsAltitude: 0,
                       horizontalAccuracy: 5, verticalAccuracy: 5, speed: v, course: 0, phase: .downhill)
        }
        XCTAssertEqual(DayAnalyzer.robustMaxSpeedKmh(pts), 36, accuracy: 0.1)
    }

    func testVerticalIgnoresSensorNoise() {
        let noisy = (0..<200).map { i in i % 2 == 0 ? 1.0 : -1.0 }
        let v = DayAnalyzer.vertical(noisy, hysteresis: 2)
        XCTAssertEqual(v.down, 0)
        XCTAssertEqual(v.up, 0)
    }

    func testBigDayIsLegend() {
        let v = VerdictMaker.verdict(verticalDown: 10_000, runs: 25, skiTime: 4 * 3600,
                                     liftTime: 2 * 3600, stoppedTime: 3600, maxSpeedKmh: 90)
        XCTAssertEqual(v.score, 100)
        XCTAssertEqual(v.title, "Leggenda della neve")
    }

    func testNoRunsVerdict() {
        let v = VerdictMaker.verdict(verticalDown: 0, runs: 0, skiTime: 0,
                                     liftTime: 0, stoppedTime: 3600, maxSpeedKmh: 0)
        XCTAssertEqual(v.score, 0)
        XCTAssertTrue(v.comment.contains("Nessuna discesa"))
    }

    func testMostlyStoppedVerdict() {
        let v = VerdictMaker.verdict(verticalDown: 2000, runs: 6, skiTime: 1800,
                                     liftTime: 1800, stoppedTime: 4 * 3600, maxSpeedKmh: 50)
        XCTAssertTrue(v.comment.contains("rifugio"))
    }
}
