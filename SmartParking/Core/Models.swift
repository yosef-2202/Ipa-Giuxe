import Foundation
import UIKit

enum OperatorNamePolicy {
    private static let exactBad: Set<String> = [
        "chưa khai tên", "chua khai ten", "nhân viên", "nhan vien", "thiết bị", "thiet bi",
        "máy chủ", "may chu", "máy con", "may con", "máy khác", "may khac",
        "server", "localhost", "unknown", "android", "iphone", "ipad", "ios",
        "windows", "macos", "linux", "chrome", "safari", "firefox", "edge",
        "web", "browser", "pc", "laptop", "desktop", "mobile", "phone"
    ]

    private static let badPatterns: [String] = [
        "^(desktop|laptop|win|workstation)-[a-z0-9_.-]+$",
        "^(sv|st|apk|ios|dev|nv)-[a-z0-9_.:-]+$",
        "^android(\\s*\\(.*\\)|\\s+apk|\\s+web)?$",
        "^(iphone|ipad|ios|macbook|pc\\s*/\\s*laptop|laptop\\s*/\\s*web|web\\s*browser)(\\s*\\(.*\\))?$",
        "^us-server(\\s*\\(.*\\))?$",
        "^thi[eế]t\\s*b[iị]\\s*\\(.*\\)$"
    ]

    @MainActor
    static func isForbiddenMachineName(_ raw: String, hardwareDeviceName: String = "", stationId: String = "") -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count < 2 || s.count > 64 { return true }
        let letterCount = s.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        if letterCount < 2 { return true }

        let low = s.lowercased()
        if exactBad.contains(low) { return true }

        let hwModel = UIDevice.current.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hwName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let candidates = [hardwareDeviceName, stationId, hwModel, hwName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { $0.count >= 2 }
        if candidates.contains(low) { return true }

        for pat in badPatterns {
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
                let range = NSRange(s.startIndex..<s.endIndex, in: s)
                if rx.firstMatch(in: s, options: [], range: range) != nil {
                    return true
                }
            }
        }
        return false
    }

    @MainActor
    static func validateOperatorName(_ raw: String, hardwareDeviceName: String = "", stationId: String = "") -> (Bool, String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = String(trimmed.prefix(64))
        if clean.count < 2 {
            return (false, "⚠️ Vui lòng nhập họ tên người thực thi (tối thiểu 2 ký tự, VD: Minh Quang)!")
        }
        if isForbiddenMachineName(clean, hardwareDeviceName: hardwareDeviceName, stationId: stationId) {
            return (false, "⚠️ Không được dùng tên máy/mã trạm làm tên người thực thi! Vui lòng nhập họ tên thật.")
        }
        return (true, clean)
    }
}

struct MemberOption: Identifiable, Codable, Hashable {
    var id: Int
    var fullName: String
}

struct AppConfig: Codable {
    static let compatPlatform = "apk"
    static let compatVersion = "3.9.14"

    var stationId: String
    var deviceName: String
    var ticketPrefix: String = "BGXGL"
    var useApi: Bool = true
    var apiUrl: String = "https://giuxe.tbgroup.run.place/api.php"
    var apiKey: String = "TBGROUP_PARKING_2026_SECRET"
    var svRelayUrl: String = "https://giuxe.onrender.com"
    var preferSvRelay: Bool = true

    var ftpHost: String = "ap-southeast-1.sftpcloud.io"
    var ftpPort: Int = 21
    var ftpUseTls: Bool = true
    var ftpUser: String = "6b0e72918c7d4c8d9e7ca3449f07ac11"
    var ftpPass: String = "UJyHjLeMSFuN45qxrRBRM8kO3DynBEIH"
    var ftpActiveDir: String = "/parking_active"
    var ftpHistoryDir: String = "/parking_history"

    var imgQualityMode: String = "fast" // "fast" | "hd"
    var darkTheme: Bool = true
    var autoCleanDays: Int = 2
    var stationActive: Bool = true

    // "HOST" (Độc lập qua SV / SQL / FTPS) | "CLIENT" (Máy con nối vào Máy chủ LAN)
    var appRole: String = "HOST"
    var hostLanEnabled: Bool = false
    var hostLanPort: Int = 5050
    var clientTargetHostIp: String = ""
    var clientTargetHostPort: Int = 5050
    var clientTargetHostName: String = ""
    var clientTargetUseHttps: Bool = false
    var clientLanToken: String = ""
    var bleMeshEnabled: Bool = true

    var pttMuted: Bool = false
    var cameraOrientation: String = "portrait" // "portrait" | "landscape"
    var cameraLens: String = "auto" // "auto" | "ultrawide" | "wide"
    var cameraZoom: Double = 1.0
    var scanFeedbackEnabled: Bool = true

    var operatorConfirmed: Bool = false
    var memberId: Int = 0
    var memberBirthDate: String = ""
    var memberPhone: String = ""
    var memberVerified: Bool = false

    @MainActor
    static func defaultStationId() -> String {
        let raw = (UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString)
            .replacingOccurrences(of: "-", with: "")
            .uppercased()
        return "IOS-\(String(raw.prefix(6)))"
    }

    @MainActor
    static func makeDefault() -> AppConfig {
        AppConfig(stationId: defaultStationId(), deviceName: "")
    }
}

struct PriceConfig: Codable {
    var priceMode: String = "FREE" // "FREE" | "PAID"
    var priceDay: Int = 5000
    var priceNight: Int = 10000
    var mysqlSynced: Bool = true
    var auditEnabled: Int = 0
    var auditSessionId: String = ""
    var auditBatchName: String = ""
    var requireMemberLogin: Bool = true

    func calculateFee(timeInStr: String?) -> Int {
        if priceMode.uppercased() == "FREE" { return 0 }
        guard let dIn = VnTime.parseDateTime(timeInStr) else { return priceDay }
        let cal = VnTime.calendar
        let now = VnTime.nowDate()
        let inDay = cal.component(.year, from: dIn) * 1000 + (cal.ordinality(of: .day, in: .year, for: dIn) ?? 1)
        let nowDay = cal.component(.year, from: now) * 1000 + (cal.ordinality(of: .day, in: .year, for: now) ?? 1)
        let nowHour = cal.component(.hour, from: now)
        return (nowDay > inDay || nowHour >= 22) ? priceNight : priceDay
    }
}

struct ParkingSession: Identifiable, Codable, Hashable {
    var id: String { sessionId }
    var sessionId: String
    var logDate: String
    var dailyStt: Int = 0
    var ticketCode: String
    var plateNumber: String = ""
    var timeIn: String = ""
    var timeOut: String? = nil
    var imgIn: String = ""
    var imgOut: String = ""
    var fee: Int = 0
    var status: String = "IN"
    var stationIn: String = ""
    var stationOut: String = ""
    var operatorIn: String = ""
    var operatorOut: String = ""
    var gpsIn: String = ""
    var gpsOut: String = ""
    var txId: String = ""
    var ftpSynced: Int = 0
    var apiSynced: Int = 0

    func toApiPayload(stationId: String, lockId: String = "") -> [String: Any] {
        var d: [String: Any] = [
            "session_id": sessionId,
            "log_date": logDate,
            "daily_stt": dailyStt,
            "ticket_code": ticketCode,
            "plate_number": plateNumber,
            "time_in": timeIn,
            "img_in": imgIn,
            "fee": fee,
            "status": status,
            "station_in": stationIn.isEmpty ? stationId : stationIn,
            "station_id": stationId
        ]
        if let tout = timeOut, !tout.isEmpty { d["time_out"] = tout }
        if !imgOut.isEmpty { d["img_out"] = imgOut }
        if !stationOut.isEmpty { d["station_out"] = stationOut }
        if !operatorIn.isEmpty { d["operator_in"] = operatorIn }
        if !operatorOut.isEmpty { d["operator_out"] = operatorOut }
        if !gpsIn.isEmpty { d["gps_in"] = gpsIn }
        if !gpsOut.isEmpty { d["gps_out"] = gpsOut }
        if !txId.isEmpty { d["tx_id"] = txId }
        if !lockId.isEmpty { d["lock_id"] = lockId }
        return d
    }

    static func fromDict(_ d: [String: Any]) -> ParkingSession? {
        func str(_ key: String) -> String {
            guard let v = d[key], !(v is NSNull) else { return "" }
            let s = "\(v)".trimmingCharacters(in: .whitespacesAndNewlines)
            return s == "null" ? "" : s
        }
        func intVal(_ key: String) -> Int {
            if let i = d[key] as? Int { return i }
            if let n = d[key] as? NSNumber { return n.intValue }
            if let s = d[key] as? String { return Int(s) ?? 0 }
            return 0
        }
        let tc = str("ticket_code").uppercased()
        if tc.isEmpty { return nil }
        let sid = str("session_id").isEmpty ? "S-\(tc)-\(VnTime.nowCompactId())" : str("session_id")
        let tout = str("time_out")
        let stRaw = str("status").uppercased()
        return ParkingSession(
            sessionId: sid,
            logDate: str("log_date").isEmpty ? VnTime.todayStr() : str("log_date"),
            dailyStt: intVal("daily_stt"),
            ticketCode: tc,
            plateNumber: str("plate_number").uppercased(),
            timeIn: str("time_in"),
            timeOut: tout.isEmpty ? nil : tout,
            imgIn: str("img_in"),
            imgOut: str("img_out"),
            fee: intVal("fee"),
            status: (stRaw == "OUT" || !tout.isEmpty) ? "OUT" : "IN",
            stationIn: str("station_in"),
            stationOut: str("station_out"),
            operatorIn: str("operator_in"),
            operatorOut: str("operator_out"),
            gpsIn: str("gps_in"),
            gpsOut: str("gps_out"),
            txId: str("tx_id"),
            ftpSynced: d["ftp_synced"] != nil ? intVal("ftp_synced") : 1,
            apiSynced: d["api_synced"] != nil ? intVal("api_synced") : 1
        )
    }
}

struct StationInfo: Identifiable, Hashable {
    var id: String { stationId }
    var stationId: String
    var deviceName: String
    var appVersion: String = ""
    var lanIp: String = ""
    var ftpOk: Bool = false
    var queuePending: Int = 0
    var activeInCount: Int = 0
    var onlineUsers: Int = 0
    var liveStatus: String = "ONLINE"
}

struct AlertItem: Identifiable, Hashable {
    var id: Int
    var alertType: String
    var ticketCode: String
    var stationId: String
    var message: String
    var status: String
    var createdAt: String
}

struct AuditInfo {
    var auditEnabled: Int = 0
    var auditSessionId: String = ""
    var auditBatchName: String = ""
    var scannedCount: Int = 0
    var expectedTotal: Int = 0
    var unsyncedCount: Int = 0
}

struct AuditHistoryEntry: Identifiable, Hashable {
    var id: String { "\(batchName)-\(timeText)" }
    var batchName: String
    var status: String
    var scannedCount: Int
    var expectedTotal: Int
    var missingCount: Int
    var timeText: String
}

struct AuditReportData {
    var ok: Bool
    var auditEnabled: Int = 0
    var auditSessionId: String = ""
    var auditBatchName: String = ""
    var scannedCount: Int = 0
    var expectedTotal: Int = 0
    var missingCount: Int = 0
    var missingTickets: [String] = []
    var history: [AuditHistoryEntry] = []
    var error: String = ""
}

struct PttMessage: Identifiable {
    var id: String { msgId }
    var msgId: String
    var senderId: String
    var senderName: String
    var targetId: String = "ALL"
    var durationMs: Int = 0
    var createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var adpcmBytes: Data = Data()
    var viaTier: String = "SV"
}

struct StorageStats {
    var rootPath: String = ""
    var syncedHistoryBytes: Int64 = 0
    var syncedHistoryFiles: Int = 0
    var activeAndPendingBytes: Int64 = 0
    var activeAndPendingFiles: Int = 0
    var databaseBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var totalSessionsInDb: Int = 0
    var syncedOutSessionsInDb: Int = 0
    var unsyncedSessionsCount: Int = 0
    var unsyncedAuditCount: Int = 0
    var unsyncedUnlockCount: Int = 0
    var diskFreeMb: Double = 0
    var diskTotalMb: Double = 0

    var totalUnsyncedPackets: Int {
        unsyncedSessionsCount + unsyncedAuditCount + unsyncedUnlockCount
    }
}

struct CheckTicketResult {
    var ok: Bool
    var mode: String = "" // "IN" | "OUT_PREPARE"
    var ticketCode: String = ""
    var session: ParkingSession? = nil
    var fee: Int = 0
    var error: String = ""
    var cooldown: Bool = false
    var retryAfterMs: Int64 = 0
    var cooldownReason: String = ""
    var lockedByOther: Bool = false
    var lockHolder: String = ""
    var ticketLocked: Bool = false
}

struct CooldownPopupState: Identifiable {
    var id = UUID()
    var ticketCode: String
    var reason: String
    var expiresAtMs: Int64
    var isLockPopup: Bool = false
    var isHardLocked: Bool = false
}

struct ActionResult {
    var ok: Bool
    var message: String = ""
    var ticketCode: String = ""
    var fee: Int = 0
}

struct DiscoveredHost: Identifiable, Hashable {
    var id: String { "\(stationId)-\(ip):\(port)" }
    var stationId: String
    var deviceName: String
    var ip: String
    var port: Int
    var activeCount: Int = 0
    var clientCount: Int = 0
    var queuePending: Int = 0
    var isPc: Bool = false
    var apiState: String = "LOCAL_READY"
    var ftpOk: Bool = false
    var lastSeenMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
}

struct ConnectedLanClient: Identifiable, Hashable {
    var id: String { clientId }
    var clientId: String
    var deviceName: String
    var ip: String
    var lastSeenMs: Int64
    var isWeb: Bool = false
    var memberId: Int = 0
    var memberVerified: Bool = false
}

struct PendingLanRequest: Identifiable, Hashable {
    var id: String { clientId }
    var clientId: String
    var deviceName: String
    var ip: String
    var isWeb: Bool = false
    var requestedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var memberId: Int = 0
    var memberVerified: Bool = false
}

struct BlePeerInfo: Identifiable, Hashable {
    var id: String { stationId }
    var stationId: String
    var uplinkScore: Int
    var pendingCount: Int
    var rssi: Int
    var lastSeenMs: Int64
    var psm: Int = 0
    var isHostRole: Bool = true
    var lanGroupId: Int = 0
}

struct UnlockQueueItem: Identifiable, Hashable {
    var id: String { ticketCode }
    var ticketCode: String
    var sessionId: String
    var mode: String
    var fee: Int
    var note: String
    var createdAt: String
}

struct AppUpdateInfo: Hashable {
    var version: String = ""
    var downloadUrl: String = ""
    var releaseNotes: String = ""
    var forceUpdate: Bool = false
}

enum AppLogLevel: String {
    case err = "ERR"
    case warn = "WARN"
    case ok = "OK"
    case info = "INFO"
}

struct AppLogEntry: Identifiable, Hashable {
    var id: Int
    var ts: String
    var level: AppLogLevel
    var text: String
    var epoch: TimeInterval
}

final class AppLogBuffer {
    static let shared = AppLogBuffer()
    private let maxEntries = 300
    private let ttlSec: TimeInterval = 900 // Tự động xóa sau 15 phút
    private let lock = NSLock()
    private var seq = 0
    private var entries: [AppLogEntry] = []

    var onChange: (() -> Void)?

    private func pruneUnlocked(now: TimeInterval) {
        let cutoff = now - ttlSec
        entries.removeAll { $0.epoch < cutoff }
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    func log(_ text: String, level: AppLogLevel = .info) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return }
        let now = Date().timeIntervalSince1970
        let ts = VnTime.nowTimeShort()
        lock.lock()
        pruneUnlocked(now: now)
        seq += 1
        entries.append(AppLogEntry(id: seq, ts: ts, level: level, text: String(clean.prefix(450)), epoch: now))
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.onChange?()
        }
    }

    func snapshot() -> [AppLogEntry] {
        let now = Date().timeIntervalSince1970
        lock.lock()
        pruneUnlocked(now: now)
        let copy = entries
        lock.unlock()
        return copy
    }

    func errorCount() -> Int {
        snapshot().filter { $0.level == .err }.count
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.onChange?()
        }
    }
}

enum AppTab: String, CaseIterable {
    case history
    case host
    case gate
    case storage
    case logs
}

enum QrScanMode: Identifiable {
    case gate
    case audit
    case lanPair

    var id: String {
        switch self {
        case .gate: return "gate"
        case .audit: return "audit"
        case .lanPair: return "lanPair"
        }
    }
}

struct ZoomPhotoTarget: Identifiable {
    var id = UUID()
    var title: String
    var relPath: String
    var image: UIImage?
}
