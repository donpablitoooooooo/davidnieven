import Foundation
import SQLite3

struct TrackPoint {
    let time: Date
    let latitude: Double
    let longitude: Double
    let gpsAltitude: Double
    let horizontalAccuracy: Double
    let verticalAccuracy: Double
    let speed: Double      // m/s, -1 se non valida
    let course: Double     // gradi, -1 se non valido
    let phase: SkiPhase
}

struct BaroSample {
    let time: Date
    let relativeAltitude: Double  // m rispetto all'inizio sessione
    let pressureKPa: Double
}

enum StoreError: Error { case sqlite(String) }

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Salvataggio su SQLite di sistema, a blocchi in un'unica transazione.
/// Usare sempre dallo stesso thread (qui: main actor).
final class TrackStore {
    private var db: OpaquePointer?

    init(url: URL? = nil) throws {
        let fileURL = try url ?? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("skilike.sqlite")
        guard sqlite3_open_v2(fileURL.path, &db,
                              SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            throw StoreError.sqlite("open failed")
        }
        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA synchronous=NORMAL;")
        try exec("""
        CREATE TABLE IF NOT EXISTS session(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            start REAL NOT NULL,
            end REAL);
        CREATE TABLE IF NOT EXISTS point(
            session_id INTEGER NOT NULL, t REAL NOT NULL,
            lat REAL NOT NULL, lon REAL NOT NULL, alt REAL,
            hacc REAL, vacc REAL, speed REAL, course REAL, phase TEXT);
        CREATE INDEX IF NOT EXISTS point_session ON point(session_id, t);
        CREATE TABLE IF NOT EXISTS baro(
            session_id INTEGER NOT NULL, t REAL NOT NULL,
            rel_alt REAL, pressure_kpa REAL);
        """)
    }

    deinit { sqlite3_close(db) }

    // MARK: - Sessioni

    func beginSession(start: Date) throws -> Int64 {
        try run("INSERT INTO session(start) VALUES(?)") {
            sqlite3_bind_double($0, 1, start.timeIntervalSince1970)
        }
        return sqlite3_last_insert_rowid(db)
    }

    func endSession(_ id: Int64, end: Date) throws {
        try run("UPDATE session SET end=? WHERE id=?") {
            sqlite3_bind_double($0, 1, end.timeIntervalSince1970)
            sqlite3_bind_int64($0, 2, id)
        }
    }

    // MARK: - Scrittura a blocchi

    func insert(points: [TrackPoint], baro: [BaroSample], sessionId: Int64) throws {
        guard !points.isEmpty || !baro.isEmpty else { return }
        try exec("BEGIN")
        do {
            let ps = try prepare("INSERT INTO point VALUES(?,?,?,?,?,?,?,?,?,?)")
            defer { sqlite3_finalize(ps) }
            for p in points {
                sqlite3_bind_int64(ps, 1, sessionId)
                sqlite3_bind_double(ps, 2, p.time.timeIntervalSince1970)
                sqlite3_bind_double(ps, 3, p.latitude)
                sqlite3_bind_double(ps, 4, p.longitude)
                sqlite3_bind_double(ps, 5, p.gpsAltitude)
                sqlite3_bind_double(ps, 6, p.horizontalAccuracy)
                sqlite3_bind_double(ps, 7, p.verticalAccuracy)
                sqlite3_bind_double(ps, 8, p.speed)
                sqlite3_bind_double(ps, 9, p.course)
                sqlite3_bind_text(ps, 10, p.phase.rawValue, -1, SQLITE_TRANSIENT)
                guard sqlite3_step(ps) == SQLITE_DONE else { throw lastError() }
                sqlite3_reset(ps)
            }

            let bs = try prepare("INSERT INTO baro VALUES(?,?,?,?)")
            defer { sqlite3_finalize(bs) }
            for b in baro {
                sqlite3_bind_int64(bs, 1, sessionId)
                sqlite3_bind_double(bs, 2, b.time.timeIntervalSince1970)
                sqlite3_bind_double(bs, 3, b.relativeAltitude)
                sqlite3_bind_double(bs, 4, b.pressureKPa)
                guard sqlite3_step(bs) == SQLITE_DONE else { throw lastError() }
                sqlite3_reset(bs)
            }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    // MARK: - Lettura

    func points(session id: Int64) throws -> [TrackPoint] {
        let s = try prepare("""
        SELECT t, lat, lon, alt, hacc, vacc, speed, course, phase
        FROM point WHERE session_id=? ORDER BY t
        """)
        defer { sqlite3_finalize(s) }
        sqlite3_bind_int64(s, 1, id)
        var out: [TrackPoint] = []
        while sqlite3_step(s) == SQLITE_ROW {
            let phaseText = sqlite3_column_text(s, 8).map { String(cString: $0) } ?? "unknown"
            out.append(TrackPoint(
                time: Date(timeIntervalSince1970: sqlite3_column_double(s, 0)),
                latitude: sqlite3_column_double(s, 1),
                longitude: sqlite3_column_double(s, 2),
                gpsAltitude: sqlite3_column_double(s, 3),
                horizontalAccuracy: sqlite3_column_double(s, 4),
                verticalAccuracy: sqlite3_column_double(s, 5),
                speed: sqlite3_column_double(s, 6),
                course: sqlite3_column_double(s, 7),
                phase: SkiPhase(rawValue: phaseText) ?? .unknown))
        }
        return out
    }

    func baro(session id: Int64) throws -> [BaroSample] {
        let s = try prepare("SELECT t, rel_alt, pressure_kpa FROM baro WHERE session_id=? ORDER BY t")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_int64(s, 1, id)
        var out: [BaroSample] = []
        while sqlite3_step(s) == SQLITE_ROW {
            out.append(BaroSample(
                time: Date(timeIntervalSince1970: sqlite3_column_double(s, 0)),
                relativeAltitude: sqlite3_column_double(s, 1),
                pressureKPa: sqlite3_column_double(s, 2)))
        }
        return out
    }

    /// Ultima sessione chiusa, se c'è.
    func lastFinishedSessionId() throws -> Int64? {
        let s = try prepare("SELECT id FROM session WHERE end IS NOT NULL ORDER BY id DESC LIMIT 1")
        defer { sqlite3_finalize(s) }
        return sqlite3_step(s) == SQLITE_ROW ? sqlite3_column_int64(s, 0) : nil
    }

    // MARK: - Helper

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw lastError() }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        return stmt
    }

    private func run(_ sql: String, bind: (OpaquePointer?) -> Void) throws {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    private func lastError() -> StoreError {
        .sqlite(String(cString: sqlite3_errmsg(db)))
    }
}
