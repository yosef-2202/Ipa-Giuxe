import Foundation
import UIKit
import SwiftUI
import Combine

@MainActor
final class ParkingViewModel: ObservableObject {
    // Config & Navigation
    @Published var config: AppConfig
    @Published var selectedTab: AppTab = .gate
    @Published var qrScanMode: QrScanMode? = nil
    @Published var showMemberLogin: Bool = false
    @Published var showPttSheet: Bool = false
    @Published var showGuideSheet: Bool = false
    @Published var showPowerOffPendingAlert: Bool = false
    @Published var zoomPhoto: ZoomPhotoTarget? = nil

    // Connection & Sync status
    @Published var apiState: String = "CHECKING" // CONNECTED | ERROR | CHECKING | LAN
    @Published var apiError: String = ""
    @Published var apiPingMs: Int64 = -1
    @Published var ftpOk: Bool = false
    @Published var ftpError: String = ""
    @Published var usingSvRelay: Bool = false
    @Published var onlineUsers: Int = 1
    @Published var whitelistCount: Int = 0
    @Published var whitelistLoaded: Bool = false
    @Published var vnClock: String = VnTime.nowTimeShort()
    @Published var isSyncing: Bool = false

    // Domain state
    @Published var priceConfig = PriceConfig()
    @Published var activeSessions: [ParkingSession] = []
    @Published var stations: [StationInfo] = []
    @Published var alerts: [AlertItem] = []
    @Published var members: [MemberOption] = []
    @Published var auditInfo = AuditInfo()
    @Published var auditReport: AuditReportData? = nil
    @Published var localAuditActive: Bool = false
    @Published var auditRecentCodes: [String] = []
    @Published var pendingQueueCount: Int = 0
    @Published var cachedValidAuditPin: String = ""

    // LAN Host / Discovery / BLE Mesh state
    @Published var localWiFiIp: String = ""
    @Published var discoveredHosts: [DiscoveredHost] = []
    @Published var pendingLanRequests: [PendingLanRequest] = []
    @Published var connectedLanClients: [ConnectedLanClient] = []
    @Published var blePeers: [BlePeerInfo] = []
    @Published var bleStatusText: String = "Đang tắt BLE"

    // App Update Info
    @Published var latestUpdate: AppUpdateInfo? = nil

    // Gate workflow
    @Published var gateMode: String = "IDLE" // IDLE | IN | OUT
    @Published var pendingInCode: String = ""
    @Published var pendingInWarning: String = ""
    @Published var preparedOutSession: ParkingSession? = nil
    @Published var preparedOutFee: Int = 0
    @Published var preparedOutInImage: UIImage? = nil
    @Published var currentLockId: String = ""
    @Published var isSubmittingGate: Bool = false
    @Published var cooldownPopup: CooldownPopupState? = nil

    // History
    @Published var historyItems: [ParkingSession] = []
    @Published var historyLoading: Bool = false
    @Published var historySourceLabel: String = ""

    // Storage
    @Published var storageStats = StorageStats()

    // Logs
    @Published var logEntries: [AppLogEntry] = []
    @Published var logErrorCount: Int = 0

    // PTT
    @Published var pttRecording: Bool = false
    @Published var pttRecordSeconds: Double = 0
    @Published var pttTargetId: String = "ALL"
    @Published var pttTargetLabel: String = "Cả nhóm"
    @Published var pttIncomingBanner: String = ""

    // Toast
    @Published var toastText: String = ""
    @Published var toastKind: String = "info" // info | ok | warn | err
    @Published var showToast: Bool = false

    // Internal services (nonisolated immutable references so background queues stay safe)
    nonisolated let imageStore: ImageStore
    nonisolated let db: ParkingDatabase
    nonisolated let validator: TicketValidator
    nonisolated let apiClient: InfinityFreeClient
    nonisolated let ftpsClient: FtpsClient
    nonisolated let lanClient: LanClient
    nonisolated let lanDiscovery = LanDiscovery()
    nonisolated let lanHostServer = LanHostServer()
    nonisolated let bleMesh: BleMeshManager
    let pttAudio = PttAudioEngine()
    let locationHelper = LocationHelper()

    // Thread-safe config snapshot + Smart SV-First Anti-Congestion Coordinator
    private let bgConfigLock = NSLock()
    private nonisolated(unsafe) var bgConfigSnapshot: AppConfig
    private nonisolated let svCoordinator = SvRelayCoordinator()

    private let configKey = "smartparking_ios_config_v1"
    private let cooldownKey = "smartparking_ios_cooldown_v1"
    private var cooldownMap: [String: (expiresMs: Int64, reason: String)] = [:]
    private var pttLastSeq: Int = 0
    private var pttLanLastSeq: Int = 0
    private nonisolated(unsafe) var syncTimer: Timer?
    private nonisolated(unsafe) var clockTimer: Timer?
    private nonisolated(unsafe) var pttRecTimer: Timer?
    private var toastWorkItem: DispatchWorkItem?
    private var syncBusy = false

    var isCapturingPhoto: Bool {
        qrScanMode != nil || (selectedTab == .gate && (gateMode == "IN" || gateMode == "OUT"))
    }

    init() {
        let loaded = Self.loadSavedConfig(key: configKey)
        self.config = loaded
        self.bgConfigSnapshot = loaded
        let store = ImageStore()
        self.imageStore = store
        self.db = ParkingDatabase(storageDir: store.rootDir)
        self.validator = TicketValidator(storageDir: store.rootDir, ticketPrefix: loaded.ticketPrefix)
        self.apiClient = InfinityFreeClient(baseUrl: loaded.apiUrl, apiKey: loaded.apiKey)
        self.ftpsClient = FtpsClient(config: loaded)
        self.lanClient = LanClient(storageDir: store.rootDir)
        self.bleMesh = BleMeshManager(stationId: loaded.stationId, apiKey: loaded.apiKey)
        self.pttAudio.muted = loaded.pttMuted
        self.localWiFiIp = LanDiscovery.getLocalWiFiIp()

        AppLogBuffer.shared.onChange = { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshLogsFromBuffer()
            }
        }

        let weakSelfBox = WeakVmBox(value: self)
        apiClient.svProxyHandler = { action, method, params, payload in
            guard let vm = weakSelfBox.value else { return nil }
            let cfg = vm.readBgConfig()
            if !cfg.stationActive && action != "check_update" { return nil }
            let fast = (action == "acquire_scan_lock" || action == "get_active")
            return ParkingViewModel.proxyApiViaSvSync(
                cfg: cfg,
                coordinator: vm.svCoordinator,
                action: action,
                method: method,
                params: params,
                payload: payload,
                timeoutSec: fast ? 2.2 : 6.0
            )
        }

        wireBleAndLanCallbacks()
        loadCooldowns()
        reloadLocalSnapshots()
        locationHelper.requestIfNeeded()

        if !config.operatorConfirmed || OperatorNamePolicy.isForbiddenMachineName(config.deviceName, stationId: config.stationId) {
            showMemberLogin = true
        }

        startTimers()
        if config.appRole == "HOST" && config.hostLanEnabled && config.stationActive {
            startHostLanServices()
        }
        if config.stationActive {
            config.bleMeshEnabled = true
            bleMesh.start()
        } else {
            bleMesh.stop()
        }
        lanDiscovery.startListenerIfNeeded(myStationId: config.stationId)

        AppLogBuffer.shared.log("[INIT] SmartParking iOS Full khởi động (\(config.stationId))", level: .ok)

        Task {
            await refreshStorageStats()
            await syncAllNow(manual: false)
            await fetchMembersList()
            await checkAppUpdateNow(silent: true)
        }
    }

    deinit {
        syncTimer?.invalidate()
        clockTimer?.invalidate()
        pttRecTimer?.invalidate()
        lanDiscovery.stopHostBeacon()
        lanDiscovery.stopListener()
        lanHostServer.stop()
        bleMesh.stop()
    }

    // MARK: - BLE & LAN Callbacks
    private func wireBleAndLanCallbacks() {
        bleMesh.onStateChanged = { [weak self] peers, status in
            Task { @MainActor [weak self] in
                self?.blePeers = peers
                self?.bleStatusText = status
            }
        }
        bleMesh.onLocalImageLookup = { [weak self] relPath, ticketCode in
            guard let self = self else { return nil }
            if !relPath.isEmpty, let d = self.imageStore.loadLocalBytes(relPath) { return d }
            return self.imageStore.loadLocalBytes("active/\(ticketCode.uppercased()).jpg")
        }
        bleMesh.onIncomingRelaySession = { [weak self] action, sessDict, imgData in
            guard let self = self, var sess = ParkingSession.fromDict(sessDict) else { return false }
            if let img = imgData, !img.isEmpty {
                if action.uppercased() == "IN" {
                    sess.imgIn = self.imageStore.saveActiveImage(ticketCode: sess.ticketCode, data: img)
                } else {
                    let fn = "\(sess.ticketCode)_\(VnTime.nowCompactId())_OUT.jpg"
                    sess.imgOut = self.imageStore.saveHistoryImage(logDate: sess.logDate, filename: fn, data: img)
                }
            }
            sess.ftpSynced = 0
            sess.apiSynced = 0
            self.db.upsertSession(sess)
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.reloadLocalSnapshots()
                await self.syncAllNow(manual: false)
            }
            return true
        }
        bleMesh.onIncomingPttVoice = { [weak self] msg in
            Task { @MainActor [weak self] in
                guard let self = self, msg.senderId != self.config.stationId else { return }
                self.pttIncomingBanner = "🔵 \(msg.senderName) (BLE)"
                self.pttAudio.playAdpcm(msg.adpcmBytes)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    self?.pttIncomingBanner = ""
                }
            }
        }

        lanDiscovery.onHostsUpdated = { [weak self] list in
            Task { @MainActor [weak self] in
                self?.discoveredHosts = list
            }
        }

        lanHostServer.onSecurityChanged = { [weak self] pend, app in
            Task { @MainActor [weak self] in
                self?.pendingLanRequests = pend
                self?.connectedLanClients = app
            }
        }
        lanHostServer.onStatusRequest = { [weak self] in
            guard let self = self else { return ["ok": true] }
            return self.buildLanHostStatusPayload()
        }
        lanHostServer.onCheckTicket = { [weak self] code in
            guard let self = self else { return ["ok": false] }
            let (ok, normOrErr) = self.validator.validate(code)
            if !ok { return ["ok": false, "error": normOrErr] }
            if let ex = self.db.getActiveSession(ticketCode: normOrErr) {
                return ["ok": true, "mode": "OUT_PREPARE", "ticket_code": normOrErr, "session": ex.toApiPayload(stationId: self.readBgConfig().stationId)]
            }
            return ["ok": true, "mode": "IN", "ticket_code": normOrErr]
        }
        lanHostServer.onLookupRequest = { [weak self] q, dateStr, status in
            guard let self = self else { return ["ok": true, "items": []] }
            let cfg = self.readBgConfig()
            let items = self.db.searchLocal(q: q, dateStr: dateStr, status: status).map { $0.toApiPayload(stationId: cfg.stationId) }
            return ["ok": true, "items": items]
        }
        lanHostServer.onImageRequest = { [weak self] rel in
            self?.imageStore.loadLocalBytes(rel)
        }
        lanHostServer.onPttIncoming = { [weak self] msg in
            Task { @MainActor [weak self] in
                guard let self = self, msg.senderId != self.config.stationId else { return }
                self.pttIncomingBanner = "📶 \(msg.senderName) (LAN)"
                self.pttAudio.playAdpcm(msg.adpcmBytes)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    self?.pttIncomingBanner = ""
                }
            }
        }
        lanHostServer.onActionRequest = { [weak self] path, payload in
            guard let self = self else { return ["ok": false] }
            return self.handleLanHostAction(path: path, payload: payload)
        }
    }

    private nonisolated func buildLanHostStatusPayload() -> [String: Any] {
        let cfg = readBgConfig()
        let active = db.getAllActiveSessions().map { $0.toApiPayload(stationId: cfg.stationId) }
        return [
            "ok": true,
            "station_id": cfg.stationId,
            "active_tickets": validator.getSortedList(),
            "active_sessions": active,
            "price": ["price_mode": "FREE", "price_day": 5000, "price_night": 10000]
        ]
    }

    private nonisolated func handleLanHostAction(path: String, payload: [String: Any]) -> [String: Any] {
        let cfg = readBgConfig()
        switch path {
        case "/lan/scan_in":
            let code = validator.normalize("\(payload["code"] ?? "")")
            let plate = "\(payload["plate"] ?? "")".uppercased()
            let op = "\(payload["operator_name"] ?? cfg.deviceName)"
            let gps = "\(payload["gps"] ?? "")"
            var relIn = "active/\(code).jpg"
            if let b64 = payload["image_b64"] as? String, let d = Data(base64Encoded: b64) {
                relIn = imageStore.saveActiveImage(ticketCode: code, data: d)
            }
            let sess = ParkingSession(
                sessionId: "\(cfg.stationId)-\(VnTime.nowCompactId())-\(UUID().uuidString.prefix(4).uppercased())",
                logDate: VnTime.todayStr(),
                ticketCode: code,
                plateNumber: plate,
                timeIn: VnTime.nowDateTimeStr(),
                imgIn: relIn,
                status: "IN",
                stationIn: cfg.stationId,
                operatorIn: op,
                gpsIn: gps,
                ftpSynced: 0,
                apiSynced: 0
            )
            db.upsertSession(sess)
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.reloadLocalSnapshots()
                await self.syncAllNow(manual: false)
            }
            return ["ok": true, "persisted": true, "ticket_code": code]
        case "/lan/confirm_out", "/lan/force_out_offline":
            let code = validator.normalize("\(payload["ticket_code"] ?? payload["code"] ?? "")")
            let existing = db.getActiveSession(ticketCode: code)
            let today = VnTime.todayStr()
            var relOut = ""
            if let b64 = payload["image_b64"] as? String, let d = Data(base64Encoded: b64) {
                relOut = imageStore.saveHistoryImage(logDate: today, filename: "\(code)_\(VnTime.nowCompactId())_OUT.jpg", data: d)
            }
            var outSess = existing ?? ParkingSession(sessionId: "\(cfg.stationId)-\(VnTime.nowCompactId())", logDate: today, ticketCode: code, timeIn: VnTime.nowDateTimeStr(), status: "OUT")
            outSess.logDate = today
            outSess.timeOut = VnTime.nowDateTimeStr()
            outSess.imgOut = relOut
            outSess.status = "OUT"
            outSess.stationOut = cfg.stationId
            outSess.operatorOut = "\(payload["operator_name"] ?? cfg.deviceName)"
            outSess.ftpSynced = 0
            outSess.apiSynced = 0
            db.upsertSession(outSess)
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.reloadLocalSnapshots()
                await self.syncAllNow(manual: false)
            }
            return ["ok": true, "persisted": true, "ticket_code": code]
        case "/lan/audit_scan":
            let code = validator.normalize("\(payload["code"] ?? "")")
            let staff = "\(payload["staff_name"] ?? "")"
            _ = db.enqueueAuditScan(auditSessionId: "LOCAL", ticketCode: code, scannedBy: staff, stationId: cfg.stationId)
            return ["ok": true]
        default:
            return ["ok": true]
        }
    }

    // MARK: - Config Persistence
    private static func loadSavedConfig(key: String) -> AppConfig {
        if let data = UserDefaults.standard.data(forKey: key),
           let cfg = try? JSONDecoder().decode(AppConfig.self, from: data) {
            return cfg
        }
        return AppConfig.makeDefault()
    }

    private nonisolated func readBgConfig() -> AppConfig {
        bgConfigLock.lock()
        defer { bgConfigLock.unlock() }
        return bgConfigSnapshot
    }

    func saveConfig() {
        bgConfigLock.lock()
        bgConfigSnapshot = config
        bgConfigLock.unlock()
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: configKey)
        }
        validator.ticketPrefix = config.ticketPrefix
        apiClient.updateCredentials(baseUrl: config.apiUrl, apiKey: config.apiKey)
        ftpsClient.updateConfig(config)
        bleMesh.updateIdentity(stationId: config.stationId, apiKey: config.apiKey)
        pttAudio.muted = config.pttMuted
    }

    func toggleTheme() {
        config.darkTheme.toggle()
        saveConfig()
    }

    func toggleImageQuality() {
        config.imgQualityMode = config.imgQualityMode == "hd" ? "fast" : "hd"
        saveConfig()
        toast(config.imgQualityMode == "hd" ? "Ảnh chế độ Nét (HD)" : "Ảnh chế độ Nhanh (~30KB)", kind: "info")
    }

    func toggleStationPower(force: Bool = false) {
        if config.stationActive && !force && pendingQueueCount > 0 {
            showPowerOffPendingAlert = true
            return
        }
        config.stationActive.toggle()
        saveConfig()
        if config.stationActive {
            if config.appRole == "HOST" && config.hostLanEnabled { startHostLanServices() }
            config.bleMeshEnabled = true
            saveConfig()
            bleMesh.start()
            toast("🟢 Đã bật trạm làm việc", kind: "ok")
            Task { await syncAllNow(manual: true) }
        } else {
            lanHostServer.stop()
            lanDiscovery.stopHostBeacon()
            bleMesh.stop()
            toast("🔴 Đã tạm tắt trạm (tiết kiệm pin & 4G)", kind: "warn")
        }
    }

    func saveCameraPrefs(orientation: String? = nil, lens: String? = nil, zoom: Double? = nil, feedback: Bool? = nil) {
        if let o = orientation { config.cameraOrientation = o == "landscape" ? "landscape" : "portrait" }
        if let l = lens { config.cameraLens = l }
        if let z = zoom { config.cameraZoom = max(0.5, min(3.0, (z * 10).rounded() / 10.0)) }
        if let f = feedback { config.scanFeedbackEnabled = f }
        saveConfig()

        let mid = config.memberId
        let op = config.deviceName
        let ori = config.cameraOrientation
        let zVal = config.cameraZoom
        let lVal = config.cameraLens
        let client = self.apiClient
        Task.detached {
            guard mid > 0 else { return }
            _ = try? client.request(
                action: "save_member_prefs",
                method: "POST",
                payload: [
                    "member_id": mid,
                    "full_name": op,
                    "camera_orientation": ori,
                    "camera_zoom": zVal,
                    "camera_lens": lVal
                ]
            )
        }
    }

    // MARK: - LAN Host & BLE Toggles
    func toggleHostLanServer(_ enabled: Bool) {
        config.appRole = "HOST"
        config.hostLanEnabled = enabled
        saveConfig()
        if enabled {
            startHostLanServices()
            toast("📡 Đã bật Máy chủ LAN (Cổng \(config.hostLanPort))", kind: "ok")
        } else {
            lanHostServer.stop()
            lanDiscovery.stopHostBeacon()
            toast("Đã tắt Máy chủ LAN", kind: "info")
        }
    }

    private func startHostLanServices() {
        localWiFiIp = LanDiscovery.getLocalWiFiIp()
        _ = lanHostServer.start(port: config.hostLanPort)
        let cfg = config
        lanDiscovery.startHostBeacon { [weak self] in
            let s = self?.readBgConfig() ?? cfg
            return [
                "station_id": s.stationId,
                "device_name": s.deviceName.isEmpty ? s.stationId : s.deviceName,
                "port": s.hostLanPort,
                "is_pc": false,
                "api_state": "LOCAL_READY",
                "client_count": self?.lanHostServer.approvedCount() ?? 0
            ]
        }
    }

    func startLanHostScan() {
        localWiFiIp = LanDiscovery.getLocalWiFiIp()
        lanDiscovery.scanForHostsOnce(myStationId: config.stationId)
        toast("🔍 Đang quét Máy chủ LAN cùng WiFi...", kind: "info")
    }

    func connectToDiscoveredHost(_ host: DiscoveredHost) async {
        config.appRole = "CLIENT"
        config.hostLanEnabled = false
        lanHostServer.stop()
        lanDiscovery.stopHostBeacon()
        config.clientTargetHostIp = host.ip
        config.clientTargetHostPort = host.port
        config.clientTargetHostName = host.deviceName
        config.clientTargetUseHttps = host.isPc && host.port == 5000
        saveConfig()
        await requestJoinLanHost()
    }

    func approveLanClient(_ clientId: String) {
        lanHostServer.approveClient(clientId: clientId)
        toast("✅ Đã duyệt máy con \(clientId)", kind: "ok")
    }

    func rejectLanClient(_ clientId: String) {
        lanHostServer.rejectClient(clientId: clientId)
    }

    func kickLanClient(_ clientId: String) {
        lanHostServer.kickClient(clientId: clientId)
        toast("Đã ngắt kết nối \(clientId)", kind: "warn")
    }

    func toggleBleMesh(_ enabled: Bool) {
        if !config.stationActive {
            bleMesh.stop()
            toast("BLE chỉ hoạt động khi trạm đang BẬT (Online)", kind: "info")
            return
        }
        config.bleMeshEnabled = true
        saveConfig()
        bleMesh.start()
        toast("🔵 BLE Mesh tự động bật khi trạm Online", kind: "ok")
    }

    // MARK: - Timers
    private func startTimers() {
        clockTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.vnClock = VnTime.nowTimeShort()
            }
        }
        syncTimer = Timer.scheduledTimer(withTimeInterval: 20.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.config.stationActive else { return }
                await self.syncAllNow(manual: false)
                await self.pollPttMessages()
            }
        }
    }

    // MARK: - Toast & Logs
    func toast(_ message: String, kind: String = "info", duration: TimeInterval = 2.6) {
        toastText = message
        toastKind = kind
        showToast = true
        toastWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.showToast = false
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }

    func refreshLogsFromBuffer() {
        let items = AppLogBuffer.shared.snapshot()
        logEntries = items
        logErrorCount = items.filter { $0.level == .err }.count
    }

    func clearLogs() {
        guard config.operatorConfirmed else {
            showMemberLogin = true
            return
        }
        AppLogBuffer.shared.clear()
        AppLogBuffer.shared.log("[LOG] Đã xóa nhật ký bởi \(config.deviceName)", level: .info)
        toast("Đã xóa nhật ký!", kind: "ok")
    }

    // MARK: - Cooldown Persistence
    private func loadCooldowns() {
        guard let dict = UserDefaults.standard.dictionary(forKey: cooldownKey) as? [String: [String: Any]] else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        for (tc, obj) in dict {
            let exp = (obj["exp"] as? NSNumber)?.int64Value ?? 0
            let reason = "\(obj["reason"] ?? "")"
            if exp > nowMs { cooldownMap[tc] = (exp, reason) }
        }
    }

    private func persistCooldowns() {
        var out: [String: [String: Any]] = [:]
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        for (tc, val) in cooldownMap where val.expiresMs > nowMs {
            out[tc] = ["exp": val.expiresMs, "reason": val.reason]
        }
        UserDefaults.standard.set(out, forKey: cooldownKey)
    }

    func setCardCooldown(_ ticketCode: String, reason: String, durationMs: Int64 = 35_000) {
        let tc = ticketCode.uppercased()
        cooldownMap[tc] = (Int64(Date().timeIntervalSince1970 * 1000) + durationMs, reason)
        persistCooldowns()
    }

    func clearCardCooldown(_ ticketCode: String) {
        let tc = validator.normalize(ticketCode)
        cooldownMap.removeValue(forKey: tc)
        persistCooldowns()
        if cooldownPopup?.ticketCode == tc { cooldownPopup = nil }
        if config.appRole == "CLIENT" && !config.clientTargetHostIp.isEmpty {
            let cfg = config
            let lan = lanClient
            Task.detached {
                _ = try? lan.postJson(cfg: cfg, path: "/lan/clear_cooldown", payload: ["code": tc])
            }
        }
        toast("⚡ Đã bỏ chờ thẻ \(tc) — quét lại ngay!", kind: "ok")
    }

    // MARK: - Local Snapshots
    func reloadLocalSnapshots() {
        whitelistCount = validator.getActiveCount()
        whitelistLoaded = validator.isLoaded()
        activeSessions = db.getAllActiveSessions()
        let st = db.getStats()
        pendingQueueCount = config.appRole == "CLIENT"
            ? lanClient.pendingCount()
            : (st.unsyncedSessions + st.unsyncedAudit + st.unsyncedUnlock)
        let uplink = apiState == "CONNECTED" ? 2 : 0
        bleMesh.updateBeaconState(uplinkScore: uplink, pendingCount: pendingQueueCount, isHostRole: config.appRole == "HOST")
    }

    // MARK: - Smart SV-First Anti-Congestion Relay Helpers
    private nonisolated static func normalizedSvUrlStatic(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.isEmpty && !s.hasPrefix("http://") && !s.hasPrefix("https://") {
            s = "https://\(s)"
        }
        return s
    }

    private nonisolated func normalizedSvUrl(_ raw: String) -> String {
        Self.normalizedSvUrlStatic(raw)
    }

    private nonisolated static func proxyApiViaSvSync(
        cfg: AppConfig,
        coordinator: SvRelayCoordinator,
        action: String,
        method: String,
        params: [String: String]?,
        payload: [String: Any]?,
        timeoutSec: TimeInterval = 6.0
    ) -> [String: Any]? {
        guard cfg.appRole == "HOST", cfg.preferSvRelay else { return nil }
        let candidates = coordinator.rankedUrls(defaultUrl: normalizedSvUrlStatic(cfg.svRelayUrl))
        guard !candidates.isEmpty else { return nil }
        var body: [String: Any] = [
            "action": action,
            "method": method,
            "client_platform": AppConfig.compatPlatform,
            "client_ver": AppConfig.compatVersion
        ]
        if let p = params { body["params"] = p }
        if let pl = payload { body["payload"] = pl }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        for svUrl in candidates.prefix(2) {
            guard let url = URL(string: "\(svUrl)/api/mesh/api_proxy") else { continue }
            var req = URLRequest(url: url, timeoutInterval: timeoutSec)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue(cfg.apiKey, forHTTPHeaderField: "X-Mesh-Key")
            req.setValue(cfg.stationId, forHTTPHeaderField: "X-Mesh-Station")
            req.httpBody = bodyData

            let sem = DispatchSemaphore(value: 0)
            var out: [String: Any]?
            var statusCode = 0
            let t0 = Date().timeIntervalSince1970
            URLSession.shared.dataTask(with: req) { data, resp, _ in
                statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if statusCode == 200,
                   let data = data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (json["ok"] as? Bool) == true,
                   let result = json["result"] as? [String: Any] {
                    out = result
                }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + timeoutSec + 0.6)
            if let result = out {
                coordinator.recordSuccess(url: svUrl, rttMs: max(1, (Date().timeIntervalSince1970 - t0) * 1000))
                return result
            }
            if statusCode == 403 { return nil }
            coordinator.recordFailure(url: svUrl, congested: statusCode == 429 || statusCode == 503)
        }
        return nil
    }

    private nonisolated static func postSvStationSync(
        cfg: AppConfig,
        coordinator: SvRelayCoordinator,
        ftpOk: Bool,
        pendingCount: Int,
        activeCount: Int
    ) -> ([String: Any]?, Int64) {
        let candidates = coordinator.rankedUrls(defaultUrl: normalizedSvUrlStatic(cfg.svRelayUrl))
        guard !candidates.isEmpty else { return (nil, -1) }
        let body: [String: Any] = [
            "station_id": cfg.stationId,
            "device_name": cfg.deviceName.isEmpty ? cfg.stationId : cfg.deviceName,
            "client_platform": AppConfig.compatPlatform,
            "client_ver": AppConfig.compatVersion,
            "ftp_ok": ftpOk ? 1 : 0,
            "queue_pending": pendingCount,
            "active_in_count": activeCount,
            "online_users": 1
        ]
        guard let bd = try? JSONSerialization.data(withJSONObject: body) else { return (nil, -1) }

        for svUrl in candidates.prefix(2) {
            guard let url = URL(string: "\(svUrl)/api/mesh/station_sync") else { continue }
            var req = URLRequest(url: url, timeoutInterval: 7)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue(cfg.apiKey, forHTTPHeaderField: "X-Mesh-Key")
            req.setValue(cfg.stationId, forHTTPHeaderField: "X-Mesh-Station")
            req.httpBody = bd

            let sem = DispatchSemaphore(value: 0)
            var out: [String: Any]?
            var statusCode = 0
            let t0 = Date().timeIntervalSince1970
            URLSession.shared.dataTask(with: req) { data, resp, _ in
                statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if statusCode == 200,
                   let data = data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (json["ok"] as? Bool) == true {
                    out = json
                }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 8)
            if let res = out {
                let ping = max(1, Int64((Date().timeIntervalSince1970 - t0) * 1000))
                coordinator.recordSuccess(url: svUrl, rttMs: Double(ping))
                return (res, ping)
            }
            coordinator.recordFailure(url: svUrl, congested: statusCode == 429 || statusCode == 503)
        }
        return (nil, -1)
    }

    private nonisolated static func relaySessionToSv(
        cfg: AppConfig,
        coordinator: SvRelayCoordinator,
        action: String,
        session: ParkingSession,
        imgBytes: Data?,
        pendingBatchCount: Int = 1
    ) -> Bool {
        let candidates = coordinator.rankedUrls(defaultUrl: normalizedSvUrlStatic(cfg.svRelayUrl))
        guard !candidates.isEmpty else { return false }
        let boundary = "SP-IOS-\(UUID().uuidString)"
        var body = Data()
        func appendStr(_ s: String) { body.append(Data(s.utf8)) }

        let meta: [String: Any] = [
            "action": action,
            "need_mysql": true,
            "need_ftp": true,
            "from_station": cfg.stationId,
            "session": session.toApiPayload(stationId: cfg.stationId)
        ]
        guard let metaData = try? JSONSerialization.data(withJSONObject: meta),
              let metaStr = String(data: metaData, encoding: .utf8) else { return false }

        appendStr("--\(boundary)\r\n")
        appendStr("Content-Disposition: form-data; name=\"meta\"\r\n\r\n")
        appendStr("\(metaStr)\r\n")
        if let jpg = imgBytes, !jpg.isEmpty {
            let field = action == "IN" ? "img_in" : "img_out"
            let fname = "\(session.ticketCode)_\(action).jpg"
            appendStr("--\(boundary)\r\n")
            appendStr("Content-Disposition: form-data; name=\"\(field)\"; filename=\"\(fname)\"\r\n")
            appendStr("Content-Type: image/jpeg\r\n\r\n")
            body.append(jpg)
            appendStr("\r\n")
        }
        appendStr("--\(boundary)--\r\n")

        for svUrl in candidates.prefix(2) {
            let delaySec = coordinator.pacingDelaySec(url: svUrl, pendingCount: pendingBatchCount)
            if delaySec > 0 { Thread.sleep(forTimeInterval: delaySec) }
            guard let url = URL(string: "\(svUrl)/api/mesh/relay_session") else { continue }
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = "POST"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.setValue(cfg.apiKey, forHTTPHeaderField: "X-Mesh-Key")
            req.setValue(cfg.stationId, forHTTPHeaderField: "X-Mesh-Station")
            req.httpBody = body

            let sem = DispatchSemaphore(value: 0)
            var ok = false
            var statusCode = 0
            let t0 = Date().timeIntervalSince1970
            URLSession.shared.dataTask(with: req) { data, resp, _ in
                statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if statusCode == 200,
                   let data = data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (json["ok"] as? Bool) == true {
                    ok = true
                }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 12)
            if ok {
                let rtt = max(1, Int64((Date().timeIntervalSince1970 - t0) * 1000))
                coordinator.recordSuccess(url: svUrl, rttMs: Double(rtt))
                AppLogBuffer.shared.log("[SV-RELAY] ✓ \(action) \(session.ticketCode) (\(rtt)ms)", level: .ok)
                return true
            }
            coordinator.recordFailure(url: svUrl, congested: statusCode == 429 || statusCode == 503)
        }
        return false
    }

    // MARK: - Main Sync Loop
    func syncAllNow(manual: Bool) async {
        guard config.stationActive else { return }
        if syncBusy { return }
        syncBusy = true
        isSyncing = true
        defer {
            syncBusy = false
            isSyncing = false
        }

        let cfg = config
        if cfg.appRole == "CLIENT" {
            await syncAsLanClient(cfg: cfg, manual: manual)
            return
        }

        await flushUnsyncedQueue(cfg: cfg)

        var stateJson: [String: Any]?
        let curFtpOk = ftpOk
        let curPending = pendingQueueCount
        let curActive = activeSessions.count
        if cfg.preferSvRelay {
            let coord = svCoordinator
            let (svRes, svPing) = await Task.detached {
                ParkingViewModel.postSvStationSync(cfg: cfg, coordinator: coord, ftpOk: curFtpOk, pendingCount: curPending, activeCount: curActive)
            }.value
            stateJson = svRes
            if stateJson != nil {
                usingSvRelay = true
                ftpOk = true
                ftpError = ""
                if svPing > 0 { apiPingMs = svPing }
            }
        }

        if stateJson == nil {
            usingSvRelay = false
            let client = apiClient
            stateJson = await Task.detached {
                try? client.request(
                    action: "sync_state",
                    method: "POST",
                    payload: [
                        "station_id": cfg.stationId,
                        "device_name": cfg.deviceName.isEmpty ? cfg.stationId : cfg.deviceName,
                        "client_platform": AppConfig.compatPlatform,
                        "client_ver": AppConfig.compatVersion,
                        "ftp_ok": curFtpOk ? 1 : 0,
                        "queue_pending": curPending,
                        "active_in_count": curActive,
                        "online_users": 1
                    ]
                )
            }.value
            if stateJson != nil { apiPingMs = apiClient.lastPingMs }
        }

        if let st = stateJson {
            applyRemoteState(st)
            apiState = "CONNECTED"
            apiError = ""
            if manual { toast("✅ Đã đồng bộ dữ liệu (\(usingSvRelay ? "SV Relay" : "MySQL"))", kind: "ok") }
        } else {
            apiState = "ERROR"
            apiError = "Không kết nối được SV / MySQL"
            if manual { toast("⚠️ Mất kết nối SV/MySQL — app vẫn chạy offline bình thường", kind: "warn") }
        }

        reloadLocalSnapshots()
    }

    private func applyRemoteState(_ st: [String: Any]) {
        if let settings = st["settings"] as? [String: Any] {
            if let mode = settings["price_mode"] as? String {
                priceConfig.priceMode = mode.uppercased() == "FREE" ? "FREE" : "PAID"
            }
            if let pd = (settings["price_day"] as? NSNumber)?.intValue { priceConfig.priceDay = pd }
            if let pn = (settings["price_night"] as? NSNumber)?.intValue { priceConfig.priceNight = pn }
            if let req = settings["require_member_login"] {
                priceConfig.requireMemberLogin = "\(req)" != "0" && "\(req)".lowercased() != "false"
            }
            if let ae = (settings["audit_enabled"] as? NSNumber)?.intValue {
                priceConfig.auditEnabled = ae
                auditInfo.auditEnabled = ae
            }
            if let asid = settings["audit_session_id"] as? String {
                priceConfig.auditSessionId = asid
                auditInfo.auditSessionId = asid
            }
            if let bn = settings["audit_batch_name"] as? String {
                priceConfig.auditBatchName = bn
                auditInfo.auditBatchName = bn
            }
        }
        if let wl = st["active_tickets"] as? [String] { validator.updateActiveTickets(wl) }
        if let rawActive = st["active_sessions"] as? [[String: Any]] {
            db.replaceRemoteActiveSessions(rawActive.compactMap { ParkingSession.fromDict($0) })
        }
        if let rawStations = st["stations"] as? [[String: Any]] {
            var out: [StationInfo] = []
            var usersSum = 0
            for d in rawStations {
                let sid = "\(d["station_id"] ?? "")"
                if sid.isEmpty { continue }
                let ou = (d["online_users"] as? NSNumber)?.intValue ?? 0
                usersSum += max(0, ou)
                out.append(StationInfo(
                    stationId: sid,
                    deviceName: "\(d["device_name"] ?? sid)",
                    appVersion: "\(d["app_version"] ?? "")",
                    lanIp: "\(d["lan_ip"] ?? "")",
                    ftpOk: (d["ftp_ok"] as? NSNumber)?.intValue == 1 || (d["ftp_ok"] as? Bool) == true,
                    queuePending: (d["queue_pending"] as? NSNumber)?.intValue ?? 0,
                    activeInCount: (d["active_in_count"] as? NSNumber)?.intValue ?? 0,
                    onlineUsers: ou,
                    liveStatus: "\(d["live_status"] ?? "ONLINE")"
                ))
            }
            stations = out
            onlineUsers = max(1, usersSum)
            svCoordinator.updateStations(out)
        }
        if let rawAlerts = st["alerts"] as? [[String: Any]] {
            alerts = rawAlerts.compactMap { d in
                let id = (d["id"] as? NSNumber)?.intValue ?? 0
                if id <= 0 { return nil }
                return AlertItem(
                    id: id,
                    alertType: "\(d["alert_type"] ?? "")",
                    ticketCode: "\(d["ticket_code"] ?? "")",
                    stationId: "\(d["station_id"] ?? "")",
                    message: "\(d["message"] ?? "")",
                    status: "\(d["status"] ?? "OPEN")",
                    createdAt: "\(d["created_at"] ?? "")"
                )
            }
        }
        if let aud = st["audit"] as? [String: Any] {
            auditInfo.auditEnabled = (aud["audit_enabled"] as? NSNumber)?.intValue ?? auditInfo.auditEnabled
            auditInfo.auditSessionId = "\(aud["audit_session_id"] ?? auditInfo.auditSessionId)"
            auditInfo.auditBatchName = "\(aud["audit_batch_name"] ?? auditInfo.auditBatchName)"
            auditInfo.scannedCount = (aud["scanned_count"] as? NSNumber)?.intValue ?? 0
            auditInfo.expectedTotal = (aud["expected_total"] as? NSNumber)?.intValue ?? validator.getActiveCount()
        }
    }

    private func syncAsLanClient(cfg: AppConfig, manual: Bool) async {
        guard !cfg.clientTargetHostIp.isEmpty else {
            apiState = "LAN"
            apiError = "Chưa kết nối Máy chủ LAN"
            return
        }
        let lan = lanClient
        let pending = await Task.detached { lan.flushOfflineQueue(cfg: cfg) }.value
        pendingQueueCount = pending

        let status = await Task.detached { try? lan.getJson(cfg: cfg, path: "/lan/status") }.value
        if let st = status {
            apiState = "CONNECTED"
            apiError = ""
            apiPingMs = lanClient.lastPingMs
            if let wl = st["active_tickets"] as? [String] { validator.updateActiveTickets(wl) }
            if let rawA = st["active_sessions"] as? [[String: Any]] {
                db.replaceRemoteActiveSessions(rawA.compactMap { ParkingSession.fromDict($0) })
            }
            if let pr = st["price"] as? [String: Any] {
                priceConfig.priceMode = "\(pr["price_mode"] ?? "FREE")".uppercased() == "FREE" ? "FREE" : "PAID"
                priceConfig.priceDay = (pr["price_day"] as? NSNumber)?.intValue ?? 5000
                priceConfig.priceNight = (pr["price_night"] as? NSNumber)?.intValue ?? 10000
            }
            if manual { toast("✅ Đã đồng bộ Máy chủ LAN", kind: "ok") }
        } else {
            apiState = "ERROR"
            apiError = "Mất kết nối Máy chủ LAN"
            if manual { toast("⚠️ Không kết nối được Máy chủ LAN", kind: "warn") }
        }
        reloadLocalSnapshots()
    }

    private func flushUnsyncedQueue(cfg: AppConfig) async {
        let client = apiClient
        let ftps = ftpsClient
        let store = imageStore
        let localDb = db

        let unsynced = db.getUnsyncedSessions(useApi: cfg.useApi)
        let batchCount = unsynced.count
        let coord = svCoordinator
        for s in unsynced {
            let rel = s.status == "IN" ? s.imgIn : s.imgOut
            let imgBytes = rel.isEmpty ? nil : store.loadLocalBytes(rel)

            if cfg.preferSvRelay {
                let ok = await Task.detached {
                    ParkingViewModel.relaySessionToSv(cfg: cfg, coordinator: coord, action: s.status, session: s, imgBytes: imgBytes, pendingBatchCount: batchCount)
                }.value
                if ok {
                    localDb.markSynced(sessionId: s.sessionId, target: "MYSQL")
                    localDb.markSynced(sessionId: s.sessionId, target: "FTP")
                    if s.status == "OUT" { store.removeActiveLeftover(ticketCode: s.ticketCode) }
                    continue
                }
                AppLogBuffer.shared.log("[FALLBACK] Chuyển dự phòng SQL+FTPS cho \(s.ticketCode)", level: .warn)
            }

            if s.apiSynced == 0 {
                let act = s.status == "IN" ? "vehicle_in" : "vehicle_out"
                let okSql = await Task.detached {
                    let res = try? client.request(action: act, method: "POST", payload: s.toApiPayload(stationId: cfg.stationId))
                    return (res?["ok"] as? Bool) == true
                }.value
                if okSql {
                    localDb.markSynced(sessionId: s.sessionId, target: "MYSQL")
                } else {
                    // Backup encrypted JSON to FTP /parking_pending when SQL fails!
                    let jsonBytes = try? JSONSerialization.data(withJSONObject: s.toApiPayload(stationId: cfg.stationId))
                    if let jb = jsonBytes {
                        await Task.detached {
                            try? ftps.uploadEncrypted(remoteDir: "/parking_pending", filename: "\(s.sessionId).json", rawBytes: jb)
                        }.value
                    }
                    AppLogBuffer.shared.log("[SQL-ERR] Chưa đẩy được \(s.status) \(s.ticketCode) (đã backup /parking_pending)", level: .err)
                }
            }

            if s.ftpSynced == 0 {
                let okFtp = await Task.detached {
                    guard let raw = imgBytes, !raw.isEmpty else { return true }
                    do {
                        let remoteDir = s.status == "IN" ? cfg.ftpActiveDir : "\(cfg.ftpHistoryDir)/\(s.logDate)"
                        let fname = s.status == "IN" ? "\(s.ticketCode).jpg" : URL(fileURLWithPath: s.imgOut).lastPathComponent
                        try ftps.uploadEncrypted(remoteDir: remoteDir, filename: fname, rawBytes: raw)
                        if s.status == "OUT" { ftps.deleteActive(ticketCode: s.ticketCode) }
                        return true
                    } catch {
                        AppLogBuffer.shared.log("[FTP-ERR] Lỗi tải lên \(s.ticketCode): \(error.localizedDescription)", level: .err)
                        return false
                    }
                }.value
                if okFtp {
                    localDb.markSynced(sessionId: s.sessionId, target: "FTP")
                    ftpOk = true
                    if s.status == "OUT" { store.removeActiveLeftover(ticketCode: s.ticketCode) }
                } else {
                    ftpOk = false
                }
            }
        }

        // Flush pending unlocks / resolved outs / lost card revocations
        let unlocks = db.getUnsyncedUnlocks(limit: 25)
        for item in unlocks {
            let okU = await Task.detached {
                let res: [String: Any]?
                switch item.mode {
                case "RESOLVED_OUT":
                    res = try? client.request(action: "host_mark_resolved_out", method: "POST", payload: [
                        "ticket_code": item.ticketCode, "fee": item.fee, "operator_name": cfg.deviceName
                    ])
                case "REPORT_LOST":
                    res = try? client.request(action: "revoke_tickets", method: "POST", payload: [
                        "ticket_codes": [item.ticketCode], "status": "LOST", "note": item.note
                    ])
                default:
                    res = try? client.request(action: "host_unlock_ticket", method: "POST", payload: [
                        "ticket_code": item.ticketCode, "operator_name": cfg.deviceName
                    ])
                }
                return (res?["ok"] as? Bool) == true
            }.value
            if okU { localDb.markUnlockSynced(ticketCode: item.ticketCode) }
        }

        // Flush audit scans
        let pendingAudits = db.getUnsyncedAuditScans(limit: 40)
        for item in pendingAudits {
            let ok = await Task.detached {
                let res = try? client.request(action: "audit_scan", method: "POST", payload: item)
                return (res?["ok"] as? Bool) == true
            }.value
            if ok {
                localDb.markAuditSynced(auditSessionId: item["audit_session_id"] ?? "", ticketCode: item["ticket_code"] ?? "")
            }
        }
    }

    // MARK: - FTP /parking_pending Recovery
    func restoreFtpPendingToSql() async {
        let cfg = config
        let svUrl = normalizedSvUrl(cfg.svRelayUrl)
        if cfg.preferSvRelay && !svUrl.isEmpty, let url = URL(string: "\(svUrl)/api/ftp/restore_to_sql") {
            let opName = cfg.deviceName
            let svOk = await Task.detached { () -> String? in
                var req = URLRequest(url: url, timeoutInterval: 20)
                req.httpMethod = "POST"
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                req.setValue(opName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "", forHTTPHeaderField: "X-Operator-Name")
                req.httpBody = Data("{}".utf8)
                let sem = DispatchSemaphore(value: 0)
                var msg: String?
                URLSession.shared.dataTask(with: req) { d, r, _ in
                    if let h = r as? HTTPURLResponse, h.statusCode == 200,
                       let d = d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                       (j["ok"] as? Bool) == true {
                        msg = "\(j["message"] ?? "Đã đồng bộ FTP → SQL")"
                    }
                    sem.signal()
                }.resume()
                _ = sem.wait(timeout: .now() + 22)
                return msg
            }.value
            if let m = svOk {
                toast("☁️ \(m)", kind: "ok")
                await syncAllNow(manual: false)
                return
            }
        }

        // Direct FTPS /parking_pending recovery
        let ftps = ftpsClient
        let client = apiClient
        let restored = await Task.detached { () -> Int in
            guard let files = try? ftps.listFileNames(remoteDir: "/parking_pending") else { return -1 }
            let jsons = files.filter { $0.lowercased().hasSuffix(".json") }
            var cnt = 0
            for fn in jsons {
                guard let data = try? ftps.downloadRawDecrypted(remoteDir: "/parking_pending", filename: fn),
                      let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let act = "\(dict["status"] ?? "IN")".uppercased() == "OUT" ? "vehicle_out" : "vehicle_in"
                let res = try? client.request(action: act, method: "POST", payload: dict)
                if (res?["ok"] as? Bool) == true {
                    ftps.deleteFile(remoteDir: "/parking_pending", filename: fn)
                    cnt += 1
                }
            }
            if !jsons.isEmpty && cnt == jsons.count {
                ftps.removeEmptyDir(remoteDir: "/parking_pending")
            }
            return cnt
        }.value

        if restored >= 0 {
            toast("☁️ Đã đồng bộ \(restored) gói từ /parking_pending lên SQL!", kind: "ok")
        } else {
            toast("⚠️ Không đọc được thư mục /parking_pending trên FTPS", kind: "warn")
        }
    }

    // MARK: - Member Login
    func fetchMembersList() async {
        let client = apiClient
        let res = await Task.detached { try? client.request(action: "members_names", method: "GET") }.value
        if let arr = res?["members"] as? [[String: Any]] {
            members = arr.compactMap { d in
                let id = (d["id"] as? NSNumber)?.intValue ?? 0
                let name = "\(d["full_name"] ?? "")".trimmingCharacters(in: .whitespacesAndNewlines)
                return (id > 0 && !name.isEmpty) ? MemberOption(id: id, fullName: name) : nil
            }
        }
    }

    func verifyAndLoginMember(member: MemberOption, birthDate: String, phone: String) async -> (Bool, String) {
        if !priceConfig.requireMemberLogin {
            config.memberId = member.id
            config.deviceName = member.fullName
            config.operatorConfirmed = true
            config.memberVerified = false
            saveConfig()
            showMemberLogin = false
            toast("✅ Xin chào \(member.fullName)!", kind: "ok")
            return (true, "OK")
        }
        let client = apiClient
        let b = birthDate.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        let res = await Task.detached {
            try? client.request(action: "verify_member", method: "POST", payload: [
                "member_id": member.id, "full_name": member.fullName, "birth_date": b, "phone": p
            ])
        }.value
        if let res = res, (res["ok"] as? Bool) == true {
            config.memberId = member.id
            config.deviceName = member.fullName
            config.memberBirthDate = birthDate
            config.memberPhone = phone
            config.memberVerified = true
            config.operatorConfirmed = true
            if let prefs = res["member"] as? [String: Any] {
                if let ori = prefs["camera_orientation"] as? String { config.cameraOrientation = ori }
                if let z = (prefs["camera_zoom"] as? NSNumber)?.doubleValue { config.cameraZoom = z }
                if let l = prefs["camera_lens"] as? String, !l.isEmpty { config.cameraLens = l }
            }
            saveConfig()
            showMemberLogin = false
            toast("✅ Xác thực thành công: \(member.fullName)", kind: "ok")
            return (true, "OK")
        }
        return (false, "\(res?["error"] ?? "Sai ngày sinh hoặc số điện thoại!")")
    }

    // MARK: - Gate Workflow + Real-Time Scan Lock
    func handleScannedQr(_ code: String, mode: QrScanMode) {
        if mode != .audit { qrScanMode = nil }
        switch mode {
        case .gate: Task { await checkTicket(code) }
        case .audit: Task { await submitAuditScan(code) }
        case .lanPair: Task { await pairWithLanHostQr(code) }
        }
    }

    private func releaseActiveScanLock(ticketCode: String, lockId: String) {
        guard !ticketCode.isEmpty, !lockId.isEmpty else { return }
        let client = apiClient
        Task.detached {
            _ = try? client.request(action: "release_scan_lock", method: "POST", payload: [
                "ticket_code": ticketCode, "lock_id": lockId
            ])
        }
    }

    func checkTicket(_ rawCode: String) async {
        guard config.stationActive else {
            toast("Trạm đang TẮT — bật trạm để sử dụng!", kind: "warn")
            return
        }
        guard config.operatorConfirmed else {
            showMemberLogin = true
            return
        }
        let (valid, normOrErr) = validator.validate(rawCode)
        if !valid {
            ScanFeedback.playError(enabled: config.scanFeedbackEnabled)
            toast("⛔ \(normOrErr)", kind: "err", duration: 3.2)
            return
        }
        let tc = normOrErr

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        if let cd = cooldownMap[tc], cd.expiresMs > nowMs {
            ScanFeedback.playWarn(enabled: config.scanFeedbackEnabled)
            cooldownPopup = CooldownPopupState(ticketCode: tc, reason: cd.reason, expiresAtMs: cd.expiresMs)
            return
        }

        // Acquire real-time cross-device scan lock (prevents 2 people scanning same card simultaneously)
        let lockId = "L-\(config.stationId)-\(UUID().uuidString.prefix(8))"
        let cfg = config
        let client = apiClient
        let lan = lanClient
        let lockResp = await Task.detached { () -> [String: Any]? in
            if cfg.appRole == "CLIENT" { return nil }
            return try? client.request(action: "acquire_scan_lock", method: "POST", payload: [
                "ticket_code": tc, "lock_id": lockId, "station_id": cfg.stationId,
                "operator_name": cfg.deviceName, "mode": "SCAN", "ttl_sec": 25
            ])
        }.value

        if let lr = lockResp, (lr["locked_by_other"] as? Bool) == true {
            let holder = "\(lr["holder"] ?? lr["operator_name"] ?? "Người khác")"
            ScanFeedback.playError(enabled: config.scanFeedbackEnabled)
            cooldownPopup = CooldownPopupState(
                ticketCode: tc,
                reason: "🔒 Thẻ đang được \(holder) quét! Vui lòng chờ hoặc lấy thẻ khác.",
                expiresAtMs: nowMs + 15_000,
                isLockPopup: true,
                isHardLocked: true
            )
            return
        }
        currentLockId = lockId

        if let existing = db.getActiveSession(ticketCode: tc) {
            preparedOutSession = existing
            preparedOutFee = priceConfig.calculateFee(timeInStr: existing.timeIn)
            preparedOutInImage = nil
            gateMode = "OUT"
            ScanFeedback.playOk(enabled: config.scanFeedbackEnabled)
            Task { await loadOutInPhoto(session: existing) }
            return
        }

        let remoteCheck = await Task.detached { () -> [String: Any]? in
            if cfg.appRole == "CLIENT" && !cfg.clientTargetHostIp.isEmpty {
                return try? lan.getJson(cfg: cfg, path: "/lan/check_ticket?code=\(tc)")
            }
            return try? client.request(action: "get_active", method: "GET", params: ["ticket_code": tc])
        }.value

        if let rc = remoteCheck, let sessDict = rc["session"] as? [String: Any],
           let sess = ParkingSession.fromDict(sessDict), sess.status == "IN" {
            preparedOutSession = sess
            preparedOutFee = priceConfig.calculateFee(timeInStr: sess.timeIn)
            preparedOutInImage = nil
            gateMode = "OUT"
            ScanFeedback.playOk(enabled: config.scanFeedbackEnabled)
            Task { await loadOutInPhoto(session: sess) }
            return
        }

        pendingInCode = tc
        pendingInWarning = ""
        gateMode = "IN"
        ScanFeedback.playOk(enabled: config.scanFeedbackEnabled)
    }

    func cancelGatePanel(mode: String) {
        let tc = mode == "OUT" ? (preparedOutSession?.ticketCode ?? "") : pendingInCode
        let lid = currentLockId
        if !tc.isEmpty {
            releaseActiveScanLock(ticketCode: tc, lockId: lid)
            setCardCooldown(tc, reason: "Vừa hủy thao tác — chờ 35s tránh quét nhầm", durationMs: 35_000)
            if config.appRole == "CLIENT" && !config.clientTargetHostIp.isEmpty {
                let cfg = config
                let lan = lanClient
                Task.detached {
                    _ = try? lan.postJson(cfg: cfg, path: "/lan/cancel_checkin", payload: [
                        "code": tc, "mode": mode, "lock_id": lid
                    ])
                }
            }
        }
        resetGate()
    }

    func confirmVehicleIn(plate: String, capturedImage: UIImage) async {
        guard !isSubmittingGate, !pendingInCode.isEmpty else { return }
        isSubmittingGate = true
        defer { isSubmittingGate = false }

        let tc = pendingInCode
        let lid = currentLockId
        let cfg = config
        let cleanPlate = plate.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let gps = locationHelper.currentGpsString
        let store = imageStore
        let qMode = cfg.imgQualityMode
        let opName = cfg.deviceName
        let stId = cfg.stationId
        let zFactor = cfg.cameraZoom
        let jpgData = await Task.detached(priority: .userInitiated) {
            store.processAndStamp(
                image: capturedImage,
                qualityMode: qMode,
                ticketCode: tc,
                plate: cleanPlate,
                operatorName: opName,
                gps: gps,
                direction: "VAO",
                stationId: stId,
                zoomFactor: zFactor
            )
        }.value

        let relIn = imageStore.saveActiveImage(ticketCode: tc, data: jpgData)
        let sess = ParkingSession(
            sessionId: "\(cfg.stationId)-\(VnTime.nowCompactId())-\(UUID().uuidString.prefix(4).uppercased())",
            logDate: VnTime.todayStr(),
            ticketCode: tc,
            plateNumber: cleanPlate,
            timeIn: VnTime.nowDateTimeStr(),
            imgIn: relIn,
            status: "IN",
            stationIn: cfg.stationId,
            operatorIn: cfg.deviceName,
            gpsIn: gps,
            ftpSynced: 0,
            apiSynced: 0
        )

        db.upsertSession(sess)
        releaseActiveScanLock(ticketCode: tc, lockId: lid)
        setCardCooldown(tc, reason: "Xe vừa vào bãi — chờ 30s tránh quét 2 lần", durationMs: 30_000)
        resetGate()
        reloadLocalSnapshots()
        ScanFeedback.playOk(enabled: cfg.scanFeedbackEnabled)
        toast("✅ XE VÀO: \(tc)\(cleanPlate.isEmpty ? "" : " (\(cleanPlate))")", kind: "ok")

        let lan = lanClient
        Task.detached { [weak self] in
            if cfg.appRole == "CLIENT" {
                let payload: [String: Any] = [
                    "request_id": "IN_\(UUID().uuidString.prefix(8))",
                    "code": tc, "plate": cleanPlate,
                    "image_b64": jpgData.base64EncodedString(),
                    "operator_name": cfg.deviceName, "gps": gps
                ]
                do { _ = try lan.postJson(cfg: cfg, path: "/lan/scan_in", payload: payload) }
                catch { lan.enqueueOfflinePacket(path: "/lan/scan_in", payload: payload) }
            } else {
                await self?.syncAllNow(manual: false)
            }
        }
    }

    func forceOutOffline(plate: String, capturedImage: UIImage) async {
        guard !isSubmittingGate, !pendingInCode.isEmpty else { return }
        isSubmittingGate = true
        defer { isSubmittingGate = false }

        let tc = pendingInCode
        let lid = currentLockId
        let cfg = config
        let cleanPlate = plate.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let gps = locationHelper.currentGpsString
        let store = imageStore
        let qMode = cfg.imgQualityMode
        let opName = cfg.deviceName
        let stId = cfg.stationId
        let zFactor = cfg.cameraZoom
        let jpgData = await Task.detached(priority: .userInitiated) {
            store.processAndStamp(
                image: capturedImage, qualityMode: qMode, ticketCode: tc,
                plate: cleanPlate, operatorName: opName, gps: gps,
                direction: "RA-KHAN", stationId: stId, zoomFactor: zFactor
            )
        }.value
        let today = VnTime.todayStr()
        let relOut = imageStore.saveHistoryImage(logDate: today, filename: "\(tc)_\(VnTime.nowCompactId())_FOUT.jpg", data: jpgData)
        let fee = priceConfig.priceMode == "FREE" ? 0 : priceConfig.priceDay
        let sess = ParkingSession(
            sessionId: "\(cfg.stationId)-FOUT-\(VnTime.nowCompactId())",
            logDate: today, ticketCode: tc, plateNumber: cleanPlate,
            timeIn: VnTime.nowDateTimeStr(), timeOut: VnTime.nowDateTimeStr(),
            imgOut: relOut, fee: fee, status: "OUT",
            stationIn: cfg.stationId, stationOut: cfg.stationId,
            operatorIn: cfg.deviceName, operatorOut: cfg.deviceName,
            gpsOut: gps, ftpSynced: 0, apiSynced: 0
        )
        db.upsertSession(sess)
        releaseActiveScanLock(ticketCode: tc, lockId: lid)
        setCardCooldown(tc, reason: "Đã cho xe ra khẩn cấp", durationMs: 35_000)
        resetGate()
        reloadLocalSnapshots()
        ScanFeedback.playWarn(enabled: cfg.scanFeedbackEnabled)
        toast("⚠️ Đã cho xe RA khẩn cấp: \(tc)", kind: "warn")

        let lan = lanClient
        Task.detached { [weak self] in
            if cfg.appRole == "CLIENT" {
                let payload: [String: Any] = [
                    "request_id": "FOUT_\(UUID().uuidString.prefix(8))",
                    "code": tc, "plate": cleanPlate,
                    "image_b64": jpgData.base64EncodedString(),
                    "operator_name": cfg.deviceName, "gps": gps
                ]
                do { _ = try lan.postJson(cfg: cfg, path: "/lan/force_out_offline", payload: payload) }
                catch { lan.enqueueOfflinePacket(path: "/lan/force_out_offline", payload: payload) }
            } else {
                await self?.syncAllNow(manual: false)
            }
        }
    }

    func confirmVehicleOut(capturedImage: UIImage) async {
        guard !isSubmittingGate, let sessIn = preparedOutSession else { return }
        isSubmittingGate = true
        defer { isSubmittingGate = false }

        let cfg = config
        let tc = sessIn.ticketCode
        let lid = currentLockId
        let gps = locationHelper.currentGpsString
        let store = imageStore
        let qMode = cfg.imgQualityMode
        let opName = cfg.deviceName
        let stId = cfg.stationId
        let zFactor = cfg.cameraZoom
        let plateOut = sessIn.plateNumber
        let jpgData = await Task.detached(priority: .userInitiated) {
            store.processAndStamp(
                image: capturedImage, qualityMode: qMode, ticketCode: tc,
                plate: plateOut, operatorName: opName, gps: gps,
                direction: "RA", stationId: stId, zoomFactor: zFactor
            )
        }.value

        let today = VnTime.todayStr()
        let relOut = imageStore.saveHistoryImage(logDate: today, filename: "\(tc)_\(VnTime.nowCompactId())_OUT.jpg", data: jpgData)
        let fee = preparedOutFee

        var outSess = sessIn
        outSess.logDate = today
        outSess.timeOut = VnTime.nowDateTimeStr()
        outSess.imgOut = relOut
        outSess.fee = fee
        outSess.status = "OUT"
        outSess.stationOut = cfg.stationId
        outSess.operatorOut = cfg.deviceName
        outSess.gpsOut = gps
        outSess.ftpSynced = 0
        outSess.apiSynced = 0

        db.upsertSession(outSess)
        releaseActiveScanLock(ticketCode: tc, lockId: lid)
        setCardCooldown(tc, reason: "Đã check-out ra bãi", durationMs: 35_000)
        resetGate()
        reloadLocalSnapshots()
        ScanFeedback.playOk(enabled: cfg.scanFeedbackEnabled)
        toast("✅ XE RA: \(tc) — Thu \(VnTime.formatVnd(fee))", kind: "ok")

        let lan = lanClient
        Task.detached { [weak self] in
            if cfg.appRole == "CLIENT" {
                let payload: [String: Any] = [
                    "request_id": "OUT_\(UUID().uuidString.prefix(8))",
                    "ticket_code": tc, "session_id": sessIn.sessionId,
                    "image_b64": jpgData.base64EncodedString(),
                    "operator_name": cfg.deviceName, "gps": gps
                ]
                do { _ = try lan.postJson(cfg: cfg, path: "/lan/confirm_out", payload: payload) }
                catch { lan.enqueueOfflinePacket(path: "/lan/confirm_out", payload: payload) }
            } else {
                await self?.syncAllNow(manual: false)
            }
        }
    }

    func resetGate() {
        gateMode = "IDLE"
        pendingInCode = ""
        pendingInWarning = ""
        preparedOutSession = nil
        preparedOutFee = 0
        preparedOutInImage = nil
        currentLockId = ""
        isSubmittingGate = false
    }

    // MARK: - Image Loader (Local -> LAN -> BLE Peer -> SV /capture/ -> FTPS)
    func loadEvidenceImage(relPath: String) async -> UIImage? {
        guard config.stationActive else { return nil }
        if relPath.isEmpty { return nil }
        if let local = imageStore.loadLocalBytes(relPath), let ui = UIImage(data: local) { return ui }
        let cfg = config
        let lan = lanClient
        if cfg.appRole == "CLIENT" && !cfg.clientTargetHostIp.isEmpty {
            if let b = await Task.detached(operation: { lan.fetchImageBytes(cfg: cfg, relPath: relPath) }).value,
               let ui = UIImage(data: b) {
                imageStore.cacheDownloadedImage(relPath: relPath, data: b)
                return ui
            }
        }
        // Try nearby BLE Mesh peer before FTPS
        if cfg.bleMeshEnabled && !blePeers.isEmpty {
            let ble = bleMesh
            let tc = URL(fileURLWithPath: relPath).deletingPathExtension().lastPathComponent
            if let b = await Task.detached(operation: { ble.requestImageFromPeer(relPath: relPath, ticketCode: tc) }).value,
               let ui = UIImage(data: b) {
                imageStore.cacheDownloadedImage(relPath: relPath, data: b)
                return ui
            }
        }
        let svUrl = normalizedSvUrl(cfg.svRelayUrl)
        if !svUrl.isEmpty, let enc = relPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "\(svUrl)/capture/\(enc)") {
            let b = await Task.detached { () -> Data? in
                let sem = DispatchSemaphore(value: 0)
                var out: Data?
                URLSession.shared.dataTask(with: url) { d, r, _ in
                    if let h = r as? HTTPURLResponse, h.statusCode == 200, let d = d, !d.isEmpty { out = d }
                    sem.signal()
                }.resume()
                _ = sem.wait(timeout: .now() + 8)
                return out
            }.value
            if let data = b, let ui = UIImage(data: data) {
                imageStore.cacheDownloadedImage(relPath: relPath, data: data)
                return ui
            }
        }
        let ftps = ftpsClient
        if let b = await Task.detached(operation: { try? ftps.downloadDecrypted(relPath: relPath) }).value,
           let ui = UIImage(data: b) {
            imageStore.cacheDownloadedImage(relPath: relPath, data: b)
            return ui
        }
        return nil
    }

    private func loadOutInPhoto(session: ParkingSession) async {
        let rel = session.imgIn.isEmpty ? "active/\(session.ticketCode).jpg" : session.imgIn
        if let img = await loadEvidenceImage(relPath: rel), preparedOutSession?.sessionId == session.sessionId {
            preparedOutInImage = img
        }
    }

    // MARK: - History Lookup
    func searchHistory(query: String, dateStr: String, status: String) async {
        guard config.stationActive else {
            historyItems = []
            historyLoading = false
            return
        }
        historyLoading = true
        defer { historyLoading = false }
        let local = db.searchLocal(q: query, dateStr: dateStr, status: status)
        historyItems = local
        historySourceLabel = "Offline"

        let cfg = config
        let lan = lanClient
        if cfg.appRole == "CLIENT" && !cfg.clientTargetHostIp.isEmpty {
            let eq = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            let ed = dateStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if let res = await Task.detached(operation: { try? lan.getJson(cfg: cfg, path: "/lan/lookup?q=\(eq)&date=\(ed)&status=\(status)") }).value,
               let arr = res["items"] as? [[String: Any]] {
                historyItems = arr.compactMap { ParkingSession.fromDict($0) }
                historySourceLabel = "Máy chủ LAN"
            }
            return
        }

        let client = apiClient
        if let res = await Task.detached(operation: {
            try? client.request(action: "search_tickets", method: "GET", params: ["q": query, "date": dateStr, "status": status])
        }).value, let arr = res["items"] as? [[String: Any]] {
            var merged: [String: ParkingSession] = [:]
            for s in arr.compactMap({ ParkingSession.fromDict($0) }) { merged[s.sessionId] = s }
            for s in local { merged[s.sessionId] = s }
            historyItems = merged.values.sorted {
                if $0.status != $1.status { return $0.status == "IN" }
                return $0.timeIn > $1.timeIn
            }
            historySourceLabel = usingSvRelay ? "SV / MySQL" : "MySQL"
        }
    }

    // MARK: - Host Admin Actions (Full Parity)
    func hostResolveAlert(alertId: Int, decision: String, ticketCode: String) async {
        let tc = ticketCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if decision.uppercased() == "APPROVED" && !tc.isEmpty {
            db.forceUnlockLocal(ticketCode: tc)
            imageStore.removeActiveLeftover(ticketCode: tc)
            db.enqueueHostUnlock(ticketCode: tc, stationId: config.stationId, mode: "UNLOCK")
        }
        alerts.removeAll { $0.id == alertId || (!tc.isEmpty && $0.ticketCode.uppercased() == tc) }
        reloadLocalSnapshots()
        toast(decision.uppercased() == "APPROVED" ? "🔓 Đã mở khóa thẻ \(tc)" : "Đã bỏ qua cảnh báo \(tc)", kind: "ok")
        await syncAllNow(manual: false)
    }

    func unlockStuckTicket(_ rawCode: String) async {
        let tc = validator.normalize(rawCode)
        let opName = config.deviceName
        let sid = config.stationId
        db.forceUnlockLocal(ticketCode: tc)
        imageStore.removeActiveLeftover(ticketCode: tc)
        db.enqueueHostUnlock(ticketCode: tc, stationId: sid, mode: "UNLOCK")
        reloadLocalSnapshots()
        let client = apiClient
        let res = await Task.detached {
            try? client.request(action: "host_unlock_ticket", method: "POST", payload: [
                "ticket_code": tc, "host_station_id": sid, "operator_name": opName
            ])
        }.value
        if (res?["ok"] as? Bool) == true { db.markUnlockSynced(ticketCode: tc) }
        toast("🔓 Đã gỡ kẹt thẻ \(tc)", kind: "ok")
        await syncAllNow(manual: false)
    }

    func resolveOutStuckTicket(_ rawCode: String) async {
        let tc = validator.normalize(rawCode)
        let opName = config.deviceName
        let fee = priceConfig.priceMode == "FREE" ? 0 : priceConfig.priceDay
        db.forceUnlockLocal(ticketCode: tc)
        imageStore.removeActiveLeftover(ticketCode: tc)
        db.enqueueHostUnlock(ticketCode: tc, stationId: config.stationId, mode: "RESOLVED_OUT", fee: fee)
        reloadLocalSnapshots()
        let client = apiClient
        let res = await Task.detached {
            try? client.request(action: "host_mark_resolved_out", method: "POST", payload: [
                "ticket_code": tc, "fee": fee, "operator_name": opName
            ])
        }.value
        if (res?["ok"] as? Bool) == true { db.markUnlockSynced(ticketCode: tc) }
        toast("✅ Đã chốt xe ra thẻ \(tc)", kind: "ok")
        await syncAllNow(manual: false)
    }

    func hostReportLostTickets(rawInput: String, note: String = "") async {
        let codes = rawInput
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
            .map { validator.normalize(String($0)) }
            .filter { !$0.isEmpty }
        guard !codes.isEmpty else {
            toast("Vui lòng nhập ít nhất 1 mã thẻ báo mất!", kind: "warn")
            return
        }
        let finalNote = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Báo mất từ trạm \(config.stationId)" : note
        validator.removeTicketsLocal(codes)
        for tc in codes {
            db.forceUnlockLocal(ticketCode: tc)
            imageStore.removeActiveLeftover(ticketCode: tc)
            db.enqueueHostUnlock(ticketCode: tc, stationId: config.stationId, mode: "REPORT_LOST", note: finalNote)
        }
        reloadLocalSnapshots()
        let client = apiClient
        let res = await Task.detached {
            try? client.request(action: "revoke_tickets", method: "POST", payload: [
                "ticket_codes": codes, "status": "LOST", "note": finalNote
            ])
        }.value
        if (res?["ok"] as? Bool) == true {
            codes.forEach { db.markUnlockSynced(ticketCode: $0) }
            toast("🚫 Đã báo mất & khóa vĩnh viễn \(codes.count) thẻ!", kind: "ok")
        } else {
            toast("🚫 Đã khóa cục bộ \(codes.count) thẻ (sẽ đồng bộ sau)", kind: "warn")
        }
    }

    func savePriceConfig(mode: String, day: Int, night: Int) async {
        priceConfig.priceMode = mode == "FREE" ? "FREE" : "PAID"
        priceConfig.priceDay = max(0, day)
        priceConfig.priceNight = max(0, night)
        let pMode = priceConfig.priceMode
        let pDay = priceConfig.priceDay
        let pNight = priceConfig.priceNight
        let opName = config.deviceName
        let client = apiClient
        let res = await Task.detached {
            try? client.request(action: "save_settings", method: "POST", payload: [
                "price_mode": pMode, "price_day": pDay, "price_night": pNight, "operator_name": opName
            ])
        }.value
        toast(res?["ok"] as? Bool == true ? "💾 Đã lưu bảng giá lên MySQL!" : "⚠️ Chưa lưu được lên MySQL", kind: res?["ok"] as? Bool == true ? "ok" : "warn")
    }

    // MARK: - Full Audit Management (PIN 4 số)
    func verifyAuditPin(_ pin: String) async -> (Bool, String) {
        let p = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.count == 4 else { return (false, "Vui lòng nhập đủ 4 số PIN!") }
        let cfg = config
        let client = apiClient
        let lan = lanClient
        let res = await Task.detached { () -> [String: Any]? in
            if cfg.appRole == "CLIENT" && !cfg.clientTargetHostIp.isEmpty {
                return try? lan.postJson(cfg: cfg, path: "/lan/verify_pin", payload: ["pin": p])
            }
            return try? client.request(action: "verify_audit_pin", method: "POST", payload: ["pin": p])
        }.value
        if (res?["ok"] as? Bool) == true {
            cachedValidAuditPin = p
            return (true, "OK")
        }
        return (false, "\(res?["error"] ?? "Sai mã PIN kiểm kê!")")
    }

    func hostToggleAudit(enable: Bool, resetNew: Bool, batchName: String, pin: String) async -> ActionResult {
        let client = apiClient
        let res = await Task.detached {
            try? client.request(action: "toggle_audit", method: "POST", payload: [
                "enable": enable ? 1 : 0,
                "reset_new": resetNew ? 1 : 0,
                "batch_name": batchName.trimmingCharacters(in: .whitespacesAndNewlines),
                "pin": pin.trimmingCharacters(in: .whitespacesAndNewlines)
            ])
        }.value
        if let res = res, (res["ok"] as? Bool) == true {
            cachedValidAuditPin = pin
            auditInfo.auditEnabled = enable ? 1 : 0
            auditInfo.auditSessionId = "\(res["audit_session_id"] ?? auditInfo.auditSessionId)"
            auditInfo.auditBatchName = "\(res["audit_batch_name"] ?? batchName)"
            localAuditActive = enable
            toast(enable ? "📦 Đã mở đợt kiểm kê!" : "Đã tắt kiểm kê", kind: "ok")
            await syncAllNow(manual: false)
            return ActionResult(ok: true, message: "OK")
        }
        let err = "\(res?["error"] ?? "Không đổi được trạng thái kiểm kê!")"
        toast("⛔ \(err)", kind: "err")
        return ActionResult(ok: false, message: err)
    }

    func hostFinishAudit(note: String, revokeMissing: Bool, pin: String) async -> ActionResult {
        let client = apiClient
        let res = await Task.detached {
            try? client.request(action: "finish_audit", method: "POST", payload: [
                "note": note.trimmingCharacters(in: .whitespacesAndNewlines),
                "revoke_missing": revokeMissing ? 1 : 0,
                "pin": pin.trimmingCharacters(in: .whitespacesAndNewlines)
            ])
        }.value
        if let res = res, (res["ok"] as? Bool) == true {
            if revokeMissing, let arr = res["missing_tickets"] as? [String] {
                validator.removeTicketsLocal(arr)
            }
            auditInfo.auditEnabled = 0
            localAuditActive = false
            reloadLocalSnapshots()
            toast("✅ Đã chốt sổ kiểm kê!", kind: "ok")
            await syncAllNow(manual: false)
            return ActionResult(ok: true, message: "OK")
        }
        let err = "\(res?["error"] ?? "Không chốt sổ được!")"
        toast("⛔ \(err)", kind: "err")
        return ActionResult(ok: false, message: err)
    }

    func fetchAuditReport() async {
        let asid = auditInfo.auditSessionId
        let client = apiClient
        let res = await Task.detached {
            try? client.request(action: "audit_report", method: "GET", params: asid.isEmpty ? nil : ["audit_session_id": asid])
        }.value
        guard let res = res, (res["ok"] as? Bool) == true else {
            auditReport = AuditReportData(ok: false, error: "\(res?["error"] ?? "Không tải được báo cáo kiểm kê")")
            return
        }
        let localScanned = db.getLocalAuditScannedCodes(auditSessionId: "\(res["audit_session_id"] ?? asid)")
        var missing: [String] = []
        if let arr = res["missing_tickets"] as? [Any] {
            for el in arr {
                let code = ((el as? [String: Any])?["ticket_code"] as? String) ?? "\(el)"
                let up = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if !up.isEmpty && !localScanned.contains(up) { missing.append(up) }
            }
        }
        var hist: [AuditHistoryEntry] = []
        if let hArr = res["history"] as? [[String: Any]] {
            for h in hArr.prefix(10) {
                hist.append(AuditHistoryEntry(
                    batchName: "\(h["batch_name"] ?? "")",
                    status: "\(h["status"] ?? "")",
                    scannedCount: (h["scanned_count"] as? NSNumber)?.intValue ?? 0,
                    expectedTotal: (h["expected_total"] as? NSNumber)?.intValue ?? 0,
                    missingCount: (h["missing_count"] as? NSNumber)?.intValue ?? 0,
                    timeText: "\(h["finished_at"] ?? h["started_at"] ?? "")"
                ))
            }
        }
        auditReport = AuditReportData(
            ok: true,
            auditEnabled: (res["audit_enabled"] as? NSNumber)?.intValue ?? 0,
            auditSessionId: "\(res["audit_session_id"] ?? asid)",
            auditBatchName: "\(res["audit_batch_name"] ?? "")",
            scannedCount: (res["scanned_count"] as? NSNumber)?.intValue ?? 0,
            expectedTotal: (res["expected_total"] as? NSNumber)?.intValue ?? 0,
            missingCount: missing.count,
            missingTickets: missing,
            history: hist
        )
    }

    func submitAuditScan(_ rawCode: String) async {
        let (valid, normOrErr) = validator.validate(rawCode)
        if !valid {
            ScanFeedback.playError(enabled: config.scanFeedbackEnabled)
            toast("⛔ \(normOrErr)", kind: "err")
            return
        }
        let tc = normOrErr
        let (isNew, cnt) = db.enqueueAuditScan(
            auditSessionId: auditInfo.auditSessionId.isEmpty ? "LOCAL" : auditInfo.auditSessionId,
            ticketCode: tc,
            scannedBy: config.deviceName,
            stationId: config.stationId
        )
        auditInfo.scannedCount = max(auditInfo.scannedCount, cnt)
        if isNew {
            auditRecentCodes.insert(tc, at: 0)
            if auditRecentCodes.count > 12 { auditRecentCodes.removeLast() }
            ScanFeedback.playOk(enabled: config.scanFeedbackEnabled)
            toast("📦 Kiểm kê: \(tc) (\(auditInfo.scannedCount)/\(auditInfo.expectedTotal))", kind: "ok")
        } else {
            ScanFeedback.playWarn(enabled: config.scanFeedbackEnabled)
            toast("⚠️ Thẻ \(tc) đã quét rồi!", kind: "warn")
        }
    }

    // MARK: - LAN Client Pairing
    func pairWithLanHostQr(_ raw: String) async {
        guard let target = LanClient.parseJoinQr(raw) else {
            toast("⛔ Mã QR LAN không hợp lệ!", kind: "err")
            return
        }
        config.appRole = "CLIENT"
        config.hostLanEnabled = false
        lanHostServer.stop()
        lanDiscovery.stopHostBeacon()
        config.clientTargetHostIp = target.ip
        config.clientTargetHostPort = target.port
        config.clientTargetHostName = target.name
        config.clientTargetUseHttps = target.useHttps
        saveConfig()
        await requestJoinLanHost()
    }

    private func requestJoinLanHost() async {
        let cfg = config
        let lan = lanClient
        let res = await Task.detached {
            try? lan.postJson(cfg: cfg, path: "/lan/request_join", payload: [
                "client_id": cfg.stationId,
                "device_name": cfg.deviceName.isEmpty ? cfg.stationId : cfg.deviceName,
                "member_id": cfg.memberId,
                "member_verified": cfg.memberVerified ? 1 : 0
            ])
        }.value
        if let tok = res?["token"] as? String, !tok.isEmpty {
            config.clientLanToken = tok
            saveConfig()
            toast("✅ Đã kết nối Máy chủ LAN: \(cfg.clientTargetHostIp)", kind: "ok")
        } else {
            toast("⏳ Đã gửi yêu cầu tới \(cfg.clientTargetHostIp) — chờ Máy chủ duyệt!", kind: "info")
        }
        await syncAllNow(manual: true)
    }

    func switchToIndependentMode() {
        config.appRole = "HOST"
        config.hostLanEnabled = false
        config.clientLanToken = ""
        lanHostServer.stop()
        lanDiscovery.stopHostBeacon()
        saveConfig()
        toast("☁️ Đã chuyển sang chế độ Độc lập (SV / MySQL / FTPS)", kind: "ok")
        Task { await syncAllNow(manual: true) }
    }

    // MARK: - App Update Check
    func checkAppUpdateNow(silent: Bool = false) async {
        let client = apiClient
        let res = await Task.detached { try? client.request(action: "check_update", method: "GET") }.value
        guard let res = res, (res["ok"] as? Bool) == true else {
            if !silent { toast("⚠️ Không kiểm tra được bản cập nhật!", kind: "warn") }
            return
        }
        if let req = res["require_member_login"] {
            priceConfig.requireMemberLogin = "\(req)" != "0" && "\(req)".lowercased() != "false"
        }
        if let updates = res["app_updates"] as? [String: Any],
           let info = (updates["ios"] as? [String: Any]) ?? (updates["apk"] as? [String: Any]) {
            latestUpdate = AppUpdateInfo(
                version: "\(info["version"] ?? "")",
                downloadUrl: "\(info["download_url"] ?? "")",
                releaseNotes: "\(info["release_notes"] ?? "")",
                forceUpdate: (info["force_update"] as? NSNumber)?.intValue == 1 || (info["force_update"] as? Bool) == true
            )
            if !silent {
                toast("Phiên bản hệ thống mới nhất: v\(latestUpdate?.version ?? "1.0.0")", kind: "info")
            }
        } else if !silent {
            toast("Đang dùng bản mới nhất!", kind: "ok")
        }
    }

    // MARK: - Storage
    func refreshStorageStats() async {
        storageStats = imageStore.computeStats(db: db)
    }

    func cleanSyncedImages() async {
        let (cnt, freed) = imageStore.cleanSyncedHistoryImages(db: db, olderThanDays: 0)
        await refreshStorageStats()
        toast("🧹 Đã xóa \(cnt) ảnh đã đồng bộ (\(VnTime.formatBytes(freed)))", kind: "ok")
    }

    func cleanOldDatabaseRows() async {
        let del = db.cleanupOldSyncedOut(days: max(1, config.autoCleanDays))
        await refreshStorageStats()
        toast("🗜️ Đã dọn \(del) lượt cũ & nén SQLite", kind: "ok")
    }

    func wipeAllLocalData() async {
        imageStore.wipeAllImages()
        db.wipeAll()
        lanClient.clearQueue()
        reloadLocalSnapshots()
        await refreshStorageStats()
        toast("🗑️ Đã xóa sạch bộ nhớ cục bộ trên iPhone!", kind: "warn")
    }

    // MARK: - PTT Voice (Multi-Tier: LAN -> BLE -> SV/Cloud)
    func startPttTalk() {
        guard config.stationActive else {
            toast("Trạm đang TẮT — bật trạm để dùng bộ đàm!", kind: "warn")
            return
        }
        guard !pttRecording else { return }
        if pttAudio.startRecording() {
            pttRecording = true
            pttRecordSeconds = 0
            pttRecTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self = self, self.pttRecording else { return }
                    self.pttRecordSeconds += 0.1
                    if self.pttRecordSeconds >= 12.0 {
                        self.stopPttTalkAndSend()
                    }
                }
            }
        } else {
            toast("Không mở được Micro để phát bộ đàm!", kind: "err")
        }
    }

    func stopPttTalkAndSend() {
        guard pttRecording else { return }
        pttRecTimer?.invalidate()
        pttRecTimer = nil
        pttRecording = false
        let (adpcm, durMs) = pttAudio.stopRecordingAndEncode()
        pttRecordSeconds = 0
        guard !adpcm.isEmpty, durMs >= 200 else { return }

        let msgId = "PTT-\(UUID().uuidString.prefix(8))"
        let senderName = config.deviceName.isEmpty ? config.stationId : config.deviceName
        let msg = PttMessage(msgId: msgId, senderId: config.stationId, senderName: senderName, targetId: pttTargetId, durationMs: durMs, adpcmBytes: adpcm, viaTier: "IOS")
        let payload: [String: Any] = [
            "msg_id": msgId, "sender_id": config.stationId, "sender_name": senderName,
            "target_id": pttTargetId, "duration_ms": durMs, "audio_b64": adpcm.base64EncodedString()
        ]
        // Tier 1: BLE Mesh nearby peers
        if config.bleMeshEnabled && !blePeers.isEmpty {
            bleMesh.sendPttToPeers(msg)
        }
        let cfg = config
        let lan = lanClient
        let client = apiClient
        Task.detached { [weak self] in
            var sentOk = false
            // Tier 2: LAN Host if in CLIENT mode
            if cfg.appRole == "CLIENT" && !cfg.clientTargetHostIp.isEmpty {
                let r = try? lan.postJson(cfg: cfg, path: "/lan/ptt_send", payload: payload)
                sentOk = (r?["ok"] as? Bool) == true
            }
            // Tier 3: SV / Cloud
            if !sentOk {
                let res = try? client.request(action: "ptt_send", method: "POST", payload: payload)
                sentOk = (res?["ok"] as? Bool) == true
            }
            if sentOk {
                await MainActor.run {
                    self?.pttAudio.playChirp(freqHz: 980, durationMs: 65, gain: 0.15)
                }
            }
        }
    }

    func pollPttMessages() async {
        guard config.stationActive else { return }
        // LAN Client PTT poll
        if config.appRole == "CLIENT" && !config.clientTargetHostIp.isEmpty {
            let cfg = config
            let lan = lanClient
            let since = pttLanLastSeq
            let lRes = await Task.detached { try? lan.getJson(cfg: cfg, path: "/lan/ptt_poll?since=\(since)") }.value
            if let latest = (lRes?["latest_seq"] as? NSNumber)?.intValue { pttLanLastSeq = max(pttLanLastSeq, latest) }
            if let msgs = lRes?["messages"] as? [[String: Any]] {
                for m in msgs {
                    let sid = "\(m["sender_id"] ?? "")"
                    if sid == config.stationId { continue }
                    if let b64 = m["audio_b64"] as? String, let data = Data(base64Encoded: b64) {
                        pttIncomingBanner = "📶 \(m["sender_name"] ?? sid) đang nói..."
                        pttAudio.playAdpcm(data)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in self?.pttIncomingBanner = "" }
                    }
                }
            }
        }

        // SV / Cloud PTT poll
        let svUrl = normalizedSvUrl(config.svRelayUrl)
        guard !svUrl.isEmpty, let url = URL(string: "\(svUrl)/api/ptt/poll?since=\(pttLastSeq)&client_id=\(config.stationId)") else { return }
        let res = await Task.detached { () -> [String: Any]? in
            let sem = DispatchSemaphore(value: 0)
            var out: [String: Any]?
            URLSession.shared.dataTask(with: url) { d, r, _ in
                if let h = r as? HTTPURLResponse, h.statusCode == 200, let d = d {
                    out = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
                }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 5)
            return out
        }.value

        if let latest = (res?["latest_seq"] as? NSNumber)?.intValue {
            pttLastSeq = max(pttLastSeq, latest)
        }
        if let msgs = res?["messages"] as? [[String: Any]] {
            for m in msgs {
                let senderId = "\(m["sender_id"] ?? "")"
                if senderId == config.stationId { continue }
                let senderName = "\(m["sender_name"] ?? senderId)"
                if let b64 = m["audio_b64"] as? String, let data = Data(base64Encoded: b64) {
                    pttIncomingBanner = "🔊 \(senderName) đang nói..."
                    pttAudio.playAdpcm(data)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                        self?.pttIncomingBanner = ""
                    }
                }
            }
        }
    }
}

private final class WeakVmBox: @unchecked Sendable {
    weak var value: ParkingViewModel?
    init(value: ParkingViewModel?) {
        self.value = value
    }
}

final class SvRelayCoordinator: @unchecked Sendable {
    private struct NodeHealth {
        var ewmaMs: Double = 250.0
        var fails: Int = 0
        var cooldownUntil: TimeInterval = 0
    }
    private struct DiscoveredSv {
        var url: String
        var ftpOk: Bool
        var queuePending: Int
    }

    private let lock = NSLock()
    private var health: [String: NodeHealth] = [:]
    private var discovered: [DiscoveredSv] = []
    private var lastHealthyUrl: String = ""

    func updateStations(_ stations: [StationInfo]) {
        var list: [DiscoveredSv] = []
        for s in stations {
            let sid = s.stationId.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard sid.hasPrefix("SV-"), s.liveStatus.uppercased() == "ONLINE" else { continue }
            var u = s.lanIp.trimmingCharacters(in: .whitespacesAndNewlines)
            while u.hasSuffix("/") { u.removeLast() }
            if u.isEmpty || u == "127.0.0.1" || u == "localhost" { continue }
            if !u.hasPrefix("http://") && !u.hasPrefix("https://") {
                u = (u.hasPrefix("10.") || u.hasPrefix("192.168.") || u.contains(":")) ? "http://\(u)" : "https://\(u)"
            }
            list.append(DiscoveredSv(url: u, ftpOk: s.ftpOk, queuePending: s.queuePending))
        }
        lock.lock()
        discovered = list
        lock.unlock()
    }

    func rankedUrls(defaultUrl: String) -> [String] {
        let now = Date().timeIntervalSince1970
        lock.lock()
        defer { lock.unlock() }
        var seen = Set<String>()
        var cands: [(score: Double, url: String)] = []

        func add(_ url: String, ftpOk: Bool, queuePending: Int) {
            if url.isEmpty || seen.contains(url) { return }
            let h = health[url] ?? NodeHealth()
            if h.cooldownUntil > now { return }
            let score = (ftpOk ? 0.0 : 4000.0) + Double(queuePending) * 40.0 + h.ewmaMs + Double(h.fails) * 1500.0
            seen.insert(url)
            cands.append((score, url))
        }

        for s in discovered { add(s.url, ftpOk: s.ftpOk, queuePending: s.queuePending) }
        add(defaultUrl, ftpOk: true, queuePending: 0)

        var ordered = cands.sorted { $0.score < $1.score }.map { $0.url }
        if !lastHealthyUrl.isEmpty,
           let idx = ordered.firstIndex(of: lastHealthyUrl),
           let ch = health[lastHealthyUrl],
           ch.fails == 0 && ch.ewmaMs < 1500.0 {
            ordered.remove(at: idx)
            ordered.insert(lastHealthyUrl, at: 0)
        }
        return ordered
    }

    func recordSuccess(url: String, rttMs: Double) {
        lock.lock()
        var h = health[url] ?? NodeHealth()
        h.fails = 0
        h.cooldownUntil = 0
        h.ewmaMs = h.ewmaMs * 0.7 + max(1.0, rttMs) * 0.3
        health[url] = h
        lastHealthyUrl = url
        lock.unlock()
    }

    func recordFailure(url: String, congested: Bool) {
        let now = Date().timeIntervalSince1970
        lock.lock()
        var h = health[url] ?? NodeHealth()
        h.fails += 1
        let cd: TimeInterval
        if h.fails == 1 {
            cd = congested ? (20.0 + Double.random(in: 0...6)) : (12.0 + Double.random(in: 0...4.5))
        } else if h.fails == 2 {
            cd = 25.0 + Double.random(in: 0...8)
        } else {
            cd = min(90.0, 50.0 + Double.random(in: 0...15))
        }
        h.cooldownUntil = now + cd
        health[url] = h
        if lastHealthyUrl == url { lastHealthyUrl = "" }
        lock.unlock()
    }

    func pacingDelaySec(url: String, pendingCount: Int) -> TimeInterval {
        if pendingCount <= 2 { return 0 }
        lock.lock()
        let ewma = health[url]?.ewmaMs ?? 250.0
        lock.unlock()
        if ewma < 450 { return Double.random(in: 0.08...0.18) }
        if ewma <= 1200 { return Double.random(in: 0.22...0.45) }
        return Double.random(in: 0.50...0.85)
    }
}
