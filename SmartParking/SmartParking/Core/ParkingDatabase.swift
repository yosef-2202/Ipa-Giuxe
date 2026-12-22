import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class ParkingDatabase {
    let dbURL: URL
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.tbgroup.smartparking.sqlite")

    init(storageDir: URL) {
        self.dbURL = storageDir.appendingPathComponent("parking_ios.db")
        queue.sync {
            self.openAndMigrate()
        }
    }

    deinit {
        if let db = db { sqlite3_close(db) }
    }

    private func openAndMigrate() {
        if sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            AppLogBuffer.shared.log("[DB-ERR] Không mở được SQLite: \(dbURL.lastPathComponent)", level: .err)
            return
        }
        exec("PRAGMA journal_mode=WAL;")
        exec("PRAGMA synchronous=NORMAL;")

        exec("""
            CREATE TABLE IF NOT EXISTS sessions (
                session_id TEXT PRIMARY KEY,
                log_date TEXT,
                daily_stt INTEGER DEFAULT 0,
                ticket_code TEXT,
                plate_number TEXT DEFAULT '',
                time_in TEXT,
                time_out TEXT,
                img_in TEXT DEFAULT '',
                img_out TEXT DEFAULT '',
                fee INTEGER DEFAULT 0,
                status TEXT,
                ftp_synced INTEGER DEFAULT 0,
                api_synced INTEGER DEFAULT 0,
                station_in TEXT DEFAULT '',
                station_out TEXT DEFAULT '',
                operator_in TEXT DEFAULT '',
                operator_out TEXT DEFAULT '',
                gps_in TEXT DEFAULT '',
                gps_out TEXT DEFAULT '',
                tx_id TEXT DEFAULT ''
            );
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS remote_active_sessions (
                ticket_code TEXT PRIMARY KEY,
                session_id TEXT,
                log_date TEXT,
                plate_number TEXT DEFAULT '',
                time_in TEXT,
                img_in TEXT DEFAULT '',
                station_in TEXT DEFAULT ''
            );
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS audit_queue (
                audit_session_id TEXT,
                ticket_code TEXT,
                scanned_by TEXT DEFAULT '',
                station_id TEXT DEFAULT '',
                scanned_at TEXT,
                synced INTEGER DEFAULT 0,
                PRIMARY KEY (audit_session_id, ticket_code)
            );
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS unlock_queue (
                ticket_code TEXT PRIMARY KEY,
                session_id TEXT DEFAULT '',
                mode TEXT DEFAULT 'UNLOCK',
                fee INTEGER DEFAULT 0,
                note TEXT DEFAULT '',
                created_at TEXT,
                synced INTEGER DEFAULT 0
            );
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_sessions_time ON sessions(time_in DESC);")
        exec("CREATE INDEX IF NOT EXISTS idx_sessions_ticket ON sessions(ticket_code);")
        exec("CREATE INDEX IF NOT EXISTS idx_sessions_unsynced ON sessions(ftp_synced, api_synced);")
    }

    private func exec(_ sql: String) {
        guard let db = db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
        if let v = value {
            sqlite3_bind_text(stmt, idx, (v as NSString).utf8String, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private func colText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: c)
    }

    private func rowToSession(_ stmt: OpaquePointer?) -> ParkingSession {
        let tout = colText(stmt, 6)
        return ParkingSession(
            sessionId: colText(stmt, 0),
            logDate: colText(stmt, 1),
            dailyStt: Int(sqlite3_column_int(stmt, 2)),
            ticketCode: colText(stmt, 3),
            plateNumber: colText(stmt, 4),
            timeIn: colText(stmt, 5),
            timeOut: tout.isEmpty ? nil : tout,
            imgIn: colText(stmt, 7),
            imgOut: colText(stmt, 8),
            fee: Int(sqlite3_column_int(stmt, 9)),
            status: colText(stmt, 10),
            stationIn: colText(stmt, 13),
            stationOut: colText(stmt, 14),
            operatorIn: colText(stmt, 15),
            operatorOut: colText(stmt, 16),
            gpsIn: colText(stmt, 17),
            gpsOut: colText(stmt, 18),
            txId: colText(stmt, 19),
            ftpSynced: Int(sqlite3_column_int(stmt, 11)),
            apiSynced: Int(sqlite3_column_int(stmt, 12))
        )
    }

    func upsertSession(_ s: ParkingSession) {
        queue.sync {
            guard let db = db else { return }
            let sql = """
                INSERT OR REPLACE INTO sessions
                (session_id, log_date, daily_stt, ticket_code, plate_number, time_in, time_out,
                 img_in, img_out, fee, status, ftp_synced, api_synced,
                 station_in, station_out, operator_in, operator_out, gps_in, gps_out, tx_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, s.sessionId)
                bindText(stmt, 2, s.logDate)
                sqlite3_bind_int(stmt, 3, Int32(s.dailyStt))
                bindText(stmt, 4, s.ticketCode)
                bindText(stmt, 5, s.plateNumber)
                bindText(stmt, 6, s.timeIn)
                bindText(stmt, 7, s.timeOut)
                bindText(stmt, 8, s.imgIn)
                bindText(stmt, 9, s.imgOut)
                sqlite3_bind_int(stmt, 10, Int32(s.fee))
                bindText(stmt, 11, s.status)
                sqlite3_bind_int(stmt, 12, Int32(s.ftpSynced))
                sqlite3_bind_int(stmt, 13, Int32(s.apiSynced))
                bindText(stmt, 14, s.stationIn)
                bindText(stmt, 15, s.stationOut)
                bindText(stmt, 16, s.operatorIn)
                bindText(stmt, 17, s.operatorOut)
                bindText(stmt, 18, s.gpsIn)
                bindText(stmt, 19, s.gpsOut)
                bindText(stmt, 20, s.txId)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)

            if s.status == "IN" {
                let rSql = """
                    INSERT OR REPLACE INTO remote_active_sessions
                    (ticket_code, session_id, log_date, plate_number, time_in, img_in, station_in)
                    VALUES (?, ?, ?, ?, ?, ?, ?);
                """
                var rs: OpaquePointer?
                if sqlite3_prepare_v2(db, rSql, -1, &rs, nil) == SQLITE_OK {
                    bindText(rs, 1, s.ticketCode)
                    bindText(rs, 2, s.sessionId)
                    bindText(rs, 3, s.logDate)
                    bindText(rs, 4, s.plateNumber)
                    bindText(rs, 5, s.timeIn)
                    bindText(rs, 6, s.imgIn)
                    bindText(rs, 7, s.stationIn)
                    sqlite3_step(rs)
                }
                sqlite3_finalize(rs)
            } else {
                var ds: OpaquePointer?
                if sqlite3_prepare_v2(db, "DELETE FROM remote_active_sessions WHERE ticket_code = ?;", -1, &ds, nil) == SQLITE_OK {
                    bindText(ds, 1, s.ticketCode)
                    sqlite3_step(ds)
                }
                sqlite3_finalize(ds)
            }
        }
    }

    func markSynced(sessionId: String, target: String) {
        queue.sync {
            guard let db = db else { return }
            let col = target == "FTP" ? "ftp_synced" : "api_synced"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "UPDATE sessions SET \(col) = 1 WHERE session_id = ?;", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, sessionId)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func replaceRemoteActiveSessions(_ list: [ParkingSession]) {
        queue.sync {
            guard let db = db else { return }
            exec("BEGIN TRANSACTION;")
            exec("DELETE FROM remote_active_sessions;")
            let sql = """
                INSERT OR REPLACE INTO remote_active_sessions
                (ticket_code, session_id, log_date, plate_number, time_in, img_in, station_in)
                VALUES (?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                for s in list {
                    sqlite3_reset(stmt)
                    bindText(stmt, 1, s.ticketCode)
                    bindText(stmt, 2, s.sessionId)
                    bindText(stmt, 3, s.logDate)
                    bindText(stmt, 4, s.plateNumber)
                    bindText(stmt, 5, s.timeIn)
                    bindText(stmt, 6, s.imgIn)
                    bindText(stmt, 7, s.stationIn)
                    sqlite3_step(stmt)
                }
            }
            sqlite3_finalize(stmt)
            exec("COMMIT;")
        }
    }

    func getActiveSession(ticketCode: String) -> ParkingSession? {
        let tc = ticketCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return queue.sync {
            guard let db = db else { return nil }
            let localSql = """
                SELECT session_id, log_date, daily_stt, ticket_code, plate_number, time_in, time_out,
                       img_in, img_out, fee, status, ftp_synced, api_synced,
                       station_in, station_out, operator_in, operator_out, gps_in, gps_out, tx_id
                FROM sessions WHERE ticket_code = ? AND status = 'IN' ORDER BY time_in DESC LIMIT 1;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, localSql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, tc)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    let s = rowToSession(stmt)
                    sqlite3_finalize(stmt)
                    return s
                }
            }
            sqlite3_finalize(stmt)

            let remSql = "SELECT session_id, log_date, ticket_code, plate_number, time_in, img_in, station_in FROM remote_active_sessions WHERE ticket_code = ? LIMIT 1;"
            var rs: OpaquePointer?
            if sqlite3_prepare_v2(db, remSql, -1, &rs, nil) == SQLITE_OK {
                bindText(rs, 1, tc)
                if sqlite3_step(rs) == SQLITE_ROW {
                    let s = ParkingSession(
                        sessionId: colText(rs, 0),
                        logDate: colText(rs, 1),
                        ticketCode: colText(rs, 2),
                        plateNumber: colText(rs, 3),
                        timeIn: colText(rs, 4),
                        imgIn: colText(rs, 5),
                        status: "IN",
                        stationIn: colText(rs, 6),
                        ftpSynced: 1,
                        apiSynced: 1
                    )
                    sqlite3_finalize(rs)
                    return s
                }
            }
            sqlite3_finalize(rs)
            return nil
        }
    }

    func getAllActiveSessions() -> [ParkingSession] {
        queue.sync {
            guard let db = db else { return [] }
            var byTicket: [String: ParkingSession] = [:]

            let remSql = "SELECT session_id, log_date, ticket_code, plate_number, time_in, img_in, station_in FROM remote_active_sessions;"
            var rs: OpaquePointer?
            if sqlite3_prepare_v2(db, remSql, -1, &rs, nil) == SQLITE_OK {
                while sqlite3_step(rs) == SQLITE_ROW {
                    let tc = colText(rs, 2)
                    byTicket[tc] = ParkingSession(
                        sessionId: colText(rs, 0),
                        logDate: colText(rs, 1),
                        ticketCode: tc,
                        plateNumber: colText(rs, 3),
                        timeIn: colText(rs, 4),
                        imgIn: colText(rs, 5),
                        status: "IN",
                        stationIn: colText(rs, 6),
                        ftpSynced: 1,
                        apiSynced: 1
                    )
                }
            }
            sqlite3_finalize(rs)

            let locSql = """
                SELECT session_id, log_date, daily_stt, ticket_code, plate_number, time_in, time_out,
                       img_in, img_out, fee, status, ftp_synced, api_synced,
                       station_in, station_out, operator_in, operator_out, gps_in, gps_out, tx_id
                FROM sessions WHERE status = 'IN' ORDER BY time_in DESC;
            """
            var ls: OpaquePointer?
            if sqlite3_prepare_v2(db, locSql, -1, &ls, nil) == SQLITE_OK {
                while sqlite3_step(ls) == SQLITE_ROW {
                    let s = rowToSession(ls)
                    byTicket[s.ticketCode] = s
                }
            }
            sqlite3_finalize(ls)

            return byTicket.values.sorted { $0.timeIn > $1.timeIn }
        }
    }

    func getUnsyncedSessions(useApi: Bool) -> [ParkingSession] {
        queue.sync {
            guard let db = db else { return [] }
            let cond = useApi ? "(ftp_synced = 0 OR api_synced = 0)" : "ftp_synced = 0"
            let sql = """
                SELECT session_id, log_date, daily_stt, ticket_code, plate_number, time_in, time_out,
                       img_in, img_out, fee, status, ftp_synced, api_synced,
                       station_in, station_out, operator_in, operator_out, gps_in, gps_out, tx_id
                FROM sessions WHERE \(cond) ORDER BY time_in ASC LIMIT 120;
            """
            var out: [ParkingSession] = []
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.append(rowToSession(stmt))
                }
            }
            sqlite3_finalize(stmt)
            return out
        }
    }

    func searchLocal(q: String, dateStr: String, status: String, limit: Int = 200) -> [ParkingSession] {
        queue.sync {
            guard let db = db else { return [] }
            var clauses: [String] = []
            var binds: [String] = []
            let qc = q.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if !qc.isEmpty {
                clauses.append("(UPPER(ticket_code) LIKE ? OR UPPER(plate_number) LIKE ? OR CAST(daily_stt AS TEXT) = ?)")
                binds.append("%\(qc)%")
                binds.append("%\(qc)%")
                binds.append(qc.replacingOccurrences(of: "#", with: ""))
            }
            let dc = dateStr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !dc.isEmpty {
                clauses.append("log_date = ?")
                binds.append(dc)
            }
            let sc = status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if sc == "IN" || sc == "OUT" {
                clauses.append("status = ?")
                binds.append(sc)
            }
            let whereSql = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            let sql = """
                SELECT session_id, log_date, daily_stt, ticket_code, plate_number, time_in, time_out,
                       img_in, img_out, fee, status, ftp_synced, api_synced,
                       station_in, station_out, operator_in, operator_out, gps_in, gps_out, tx_id
                FROM sessions \(whereSql) ORDER BY CASE WHEN status='IN' THEN 0 ELSE 1 END, time_in DESC LIMIT \(limit);
            """
            var out: [ParkingSession] = []
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                for (idx, val) in binds.enumerated() {
                    bindText(stmt, Int32(idx + 1), val)
                }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.append(rowToSession(stmt))
                }
            }
            sqlite3_finalize(stmt)
            return out
        }
    }

    func forceUnlockLocal(ticketCode: String) {
        let tc = ticketCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        queue.sync {
            guard let db = db else { return }
            var s1: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM remote_active_sessions WHERE ticket_code = ?;", -1, &s1, nil) == SQLITE_OK {
                bindText(s1, 1, tc)
                sqlite3_step(s1)
            }
            sqlite3_finalize(s1)
            var s2: OpaquePointer?
            if sqlite3_prepare_v2(db, "UPDATE sessions SET status = 'OUT', time_out = COALESCE(time_out, ?), ftp_synced = 1, api_synced = 1 WHERE ticket_code = ? AND status = 'IN';", -1, &s2, nil) == SQLITE_OK {
                bindText(s2, 1, VnTime.nowDateTimeStr())
                bindText(s2, 2, tc)
                sqlite3_step(s2)
            }
            sqlite3_finalize(s2)
        }
    }

    func enqueueAuditScan(auditSessionId: String, ticketCode: String, scannedBy: String, stationId: String) -> (Bool, Int) {
        queue.sync {
            guard let db = db else { return (false, 0) }
            var isNew = false
            var stmt: OpaquePointer?
            let sql = "INSERT OR IGNORE INTO audit_queue (audit_session_id, ticket_code, scanned_by, station_id, scanned_at, synced) VALUES (?, ?, ?, ?, ?, 0);"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, auditSessionId)
                bindText(stmt, 2, ticketCode)
                bindText(stmt, 3, scannedBy)
                bindText(stmt, 4, stationId)
                bindText(stmt, 5, VnTime.nowDateTimeStr())
                if sqlite3_step(stmt) == SQLITE_DONE {
                    isNew = sqlite3_changes(db) > 0
                }
            }
            sqlite3_finalize(stmt)
            return (isNew, countInt("SELECT COUNT(*) FROM audit_queue WHERE audit_session_id = ?;", bind: auditSessionId))
        }
    }

    func getUnsyncedAuditScans(limit: Int = 50) -> [[String: String]] {
        queue.sync {
            guard let db = db else { return [] }
            var out: [[String: String]] = []
            let sql = "SELECT audit_session_id, ticket_code, scanned_by, station_id, scanned_at FROM audit_queue WHERE synced = 0 LIMIT \(limit);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.append([
                        "audit_session_id": colText(stmt, 0),
                        "ticket_code": colText(stmt, 1),
                        "scanned_by": colText(stmt, 2),
                        "station_id": colText(stmt, 3),
                        "scanned_at": colText(stmt, 4)
                    ])
                }
            }
            sqlite3_finalize(stmt)
            return out
        }
    }

    func markAuditSynced(auditSessionId: String, ticketCode: String) {
        queue.sync {
            guard let db = db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "UPDATE audit_queue SET synced = 1 WHERE audit_session_id = ? AND ticket_code = ?;", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, auditSessionId)
                bindText(stmt, 2, ticketCode)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func getLocalAuditCount(auditSessionId: String) -> Int {
        queue.sync {
            countInt("SELECT COUNT(*) FROM audit_queue WHERE audit_session_id = ?;", bind: auditSessionId)
        }
    }

    func getLocalAuditScannedCodes(auditSessionId: String) -> Set<String> {
        queue.sync {
            guard let db = db else { return [] }
            var out = Set<String>()
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT ticket_code FROM audit_queue WHERE audit_session_id = ?;", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, auditSessionId)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let tc = colText(stmt, 0).uppercased()
                    if !tc.isEmpty { out.insert(tc) }
                }
            }
            sqlite3_finalize(stmt)
            return out
        }
    }

    func enqueueHostUnlock(ticketCode: String, stationId: String, mode: String = "UNLOCK", fee: Int = 0, note: String = "") {
        let tc = ticketCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !tc.isEmpty else { return }
        queue.sync {
            guard let db = db else { return }
            var stmt: OpaquePointer?
            let sql = "INSERT OR REPLACE INTO unlock_queue (ticket_code, session_id, mode, fee, note, created_at, synced) VALUES (?, ?, ?, ?, ?, ?, 0);"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, tc)
                bindText(stmt, 2, stationId)
                bindText(stmt, 3, mode.uppercased())
                sqlite3_bind_int(stmt, 4, Int32(fee))
                bindText(stmt, 5, note)
                bindText(stmt, 6, VnTime.nowDateTimeStr())
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func getUnsyncedUnlocks(limit: Int = 30) -> [UnlockQueueItem] {
        queue.sync {
            guard let db = db else { return [] }
            var out: [UnlockQueueItem] = []
            var stmt: OpaquePointer?
            let sql = "SELECT ticket_code, session_id, mode, fee, note, created_at FROM unlock_queue WHERE synced = 0 LIMIT \(limit);"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.append(UnlockQueueItem(
                        ticketCode: colText(stmt, 0),
                        sessionId: colText(stmt, 1),
                        mode: colText(stmt, 2),
                        fee: Int(sqlite3_column_int(stmt, 3)),
                        note: colText(stmt, 4),
                        createdAt: colText(stmt, 5)
                    ))
                }
            }
            sqlite3_finalize(stmt)
            return out
        }
    }

    func markUnlockSynced(ticketCode: String) {
        let tc = ticketCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        queue.sync {
            guard let db = db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "UPDATE unlock_queue SET synced = 1 WHERE ticket_code = ?;", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, tc)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    private func countInt(_ sql: String, bind: String? = nil) -> Int {
        guard let db = db else { return 0 }
        var stmt: OpaquePointer?
        var res = 0
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            if let b = bind { bindText(stmt, 1, b) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                res = Int(sqlite3_column_int(stmt, 0))
            }
        }
        sqlite3_finalize(stmt)
        return res
    }

    func getProtectedImagePaths() -> Set<String> {
        queue.sync {
            guard let db = db else { return [] }
            var set = Set<String>()
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT img_in, img_out, ticket_code FROM sessions WHERE status = 'IN' OR ftp_synced = 0 OR api_synced = 0;", -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let i1 = colText(stmt, 0)
                    let i2 = colText(stmt, 1)
                    let tc = colText(stmt, 2)
                    if !i1.isEmpty { set.insert(i1) }
                    if !i2.isEmpty { set.insert(i2) }
                    if !tc.isEmpty { set.insert("active/\(tc).jpg") }
                }
            }
            sqlite3_finalize(stmt)
            return set
        }
    }

    func cleanupOldSyncedOut(days: Int) -> Int {
        let cutoff = VnTime.daysAgoDateStr(max(1, days))
        return queue.sync {
            guard let db = db else { return 0 }
            var stmt: OpaquePointer?
            var deleted = 0
            if sqlite3_prepare_v2(db, "DELETE FROM sessions WHERE status = 'OUT' AND ftp_synced = 1 AND api_synced = 1 AND log_date < ?;", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, cutoff)
                if sqlite3_step(stmt) == SQLITE_DONE {
                    deleted = Int(sqlite3_changes(db))
                }
            }
            sqlite3_finalize(stmt)
            exec("DELETE FROM audit_queue WHERE synced = 1;")
            exec("PRAGMA wal_checkpoint(TRUNCATE);")
            return deleted
        }
    }

    func getStats() -> (total: Int, syncedOut: Int, unsyncedSessions: Int, unsyncedAudit: Int, unsyncedUnlock: Int, dbBytes: Int64) {
        queue.sync {
            let total = countInt("SELECT COUNT(*) FROM sessions;")
            let syncedOut = countInt("SELECT COUNT(*) FROM sessions WHERE status = 'OUT' AND ftp_synced = 1 AND api_synced = 1;")
            let unsyncedS = countInt("SELECT COUNT(*) FROM sessions WHERE ftp_synced = 0 OR api_synced = 0;")
            let unsyncedA = countInt("SELECT COUNT(*) FROM audit_queue WHERE synced = 0;")
            let unsyncedU = countInt("SELECT COUNT(*) FROM unlock_queue WHERE synced = 0;")
            let bytes = Int64((try? FileManager.default.attributesOfItem(atPath: dbURL.path)[.size] as? Int64) ?? 0)
            return (total, syncedOut, unsyncedS, unsyncedA, unsyncedU, bytes)
        }
    }

    func wipeAll() {
        queue.sync {
            exec("DELETE FROM sessions;")
            exec("DELETE FROM remote_active_sessions;")
            exec("DELETE FROM audit_queue;")
            exec("DELETE FROM unlock_queue;")
            exec("VACUUM;")
        }
    }
}
