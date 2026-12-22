import Foundation

final class LanClient {
    private let queueURL: URL
    private let lock = NSLock()
    private(set) var lastPingMs: Int64 = -1

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 10
        return URLSession(configuration: cfg, delegate: TrustAllSessionDelegate(allowRedirects: true), delegateQueue: nil)
    }()

    init(storageDir: URL) {
        self.queueURL = storageDir.appendingPathComponent("lan_client_queue.json")
    }

    struct ParsedHostTarget {
        var ip: String
        var port: Int
        var name: String
        var useHttps: Bool
    }

    static func parseJoinQr(_ raw: String) -> ParsedHostTarget? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if s.hasPrefix("{"), let d = s.data(using: .utf8),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            let ip = "\(j["ip"] ?? j["host"] ?? "")".trimmingCharacters(in: .whitespacesAndNewlines)
            let port = (j["port"] as? Int) ?? Int("\(j["port"] ?? "5050")") ?? 5050
            let name = "\(j["name"] ?? j["device_name"] ?? ip)"
            let useHttps = (j["scheme"] as? String)?.lowercased() == "https"
            if !ip.isEmpty {
                return ParsedHostTarget(ip: ip, port: port, name: name, useHttps: useHttps)
            }
        }
        if let url = URL(string: s), let host = url.host, !host.isEmpty {
            let scheme = (url.scheme ?? "http").lowercased()
            let port = url.port ?? (scheme == "https" ? 5000 : 5050)
            return ParsedHostTarget(ip: host, port: port, name: host, useHttps: scheme == "https")
        }
        if s.contains(":") {
            let parts = s.split(separator: ":")
            if parts.count == 2, let p = Int(parts[1]) {
                let h = String(parts[0])
                return ParsedHostTarget(ip: h, port: p, name: h, useHttps: p == 5000)
            }
        }
        return nil
    }

    private func baseUrl(_ cfg: AppConfig) -> String {
        let scheme = cfg.clientTargetUseHttps ? "https" : "http"
        return "\(scheme)://\(cfg.clientTargetHostIp.trimmingCharacters(in: .whitespacesAndNewlines)):\(cfg.clientTargetHostPort)"
    }

    private func applyHeaders(_ req: inout URLRequest, cfg: AppConfig) {
        req.setValue(cfg.stationId, forHTTPHeaderField: "X-Client-Id")
        let encName = cfg.deviceName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cfg.deviceName
        req.setValue(encName, forHTTPHeaderField: "X-Client-Name")
        if !cfg.clientLanToken.isEmpty {
            req.setValue(cfg.clientLanToken, forHTTPHeaderField: "X-Client-Token")
        }
        if cfg.memberId > 0 {
            req.setValue("\(cfg.memberId)", forHTTPHeaderField: "X-Member-Id")
            req.setValue(cfg.memberVerified ? "1" : "0", forHTTPHeaderField: "X-Member-Verified")
        }
    }

    private func perform(_ req: URLRequest) throws -> (Int, Data) {
        let t0 = Date().timeIntervalSince1970
        let sem = DispatchSemaphore(value: 0)
        var outData = Data()
        var status = 0
        var outErr: Error?
        let task = session.dataTask(with: req) { data, resp, err in
            outData = data ?? Data()
            status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            outErr = err
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 9)
        lastPingMs = max(1, Int64((Date().timeIntervalSince1970 - t0) * 1000))
        if let e = outErr { throw e }
        return (status, outData)
    }

    func getJson(cfg: AppConfig, path: String) throws -> [String: Any] {
        guard let url = URL(string: baseUrl(cfg) + path) else {
            throw NSError(domain: "LAN", code: -1, userInfo: [NSLocalizedDescriptionKey: "Địa chỉ LAN Host không hợp lệ"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        applyHeaders(&req, cfg: cfg)
        let (code, data) = try perform(req)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if code == 401 || code == 403 {
            let msg = "\(obj["error"] ?? "Chưa được Máy chủ duyệt kết nối")"
            throw NSError(domain: "LAN", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        if !(200...299).contains(code) {
            throw NSError(domain: "LAN", code: code, userInfo: [NSLocalizedDescriptionKey: "LAN HTTP \(code)"])
        }
        return obj
    }

    func postJson(cfg: AppConfig, path: String, payload: [String: Any]) throws -> [String: Any] {
        guard let url = URL(string: baseUrl(cfg) + path) else {
            throw NSError(domain: "LAN", code: -1, userInfo: [NSLocalizedDescriptionKey: "Địa chỉ LAN Host không hợp lệ"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        applyHeaders(&req, cfg: cfg)
        let (code, data) = try perform(req)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if code == 401 || code == 403 {
            let msg = "\(obj["error"] ?? "Chưa được Máy chủ duyệt kết nối")"
            throw NSError(domain: "LAN", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        if !(200...299).contains(code) {
            throw NSError(domain: "LAN", code: code, userInfo: [NSLocalizedDescriptionKey: "LAN HTTP \(code)"])
        }
        return obj
    }

    func fetchImageBytes(cfg: AppConfig, relPath: String) -> Data? {
        guard !cfg.clientTargetHostIp.isEmpty, !relPath.isEmpty,
              let enc = relPath.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "\(baseUrl(cfg))/lan/image?path=\(enc)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        applyHeaders(&req, cfg: cfg)
        guard let (code, data) = try? perform(req), (200...299).contains(code), !data.isEmpty else { return nil }
        return data
    }

    func enqueueOfflinePacket(path: String, payload: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }
        var arr = readQueueUnlocked()
        arr.append([
            "path": path,
            "payload": payload,
            "created_at": Int64(Date().timeIntervalSince1970 * 1000)
        ])
        if arr.count > 80 {
            arr = Array(arr.suffix(80))
        }
        writeQueueUnlocked(arr)
    }

    func pendingCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return readQueueUnlocked().count
    }

    func flushOfflineQueue(cfg: AppConfig) -> Int {
        guard !cfg.clientTargetHostIp.isEmpty, !cfg.clientLanToken.isEmpty else { return pendingCount() }
        lock.lock()
        let items = readQueueUnlocked()
        lock.unlock()
        if items.isEmpty { return 0 }

        var remaining: [[String: Any]] = []
        var stopped = false
        for item in items {
            if stopped {
                remaining.append(item)
                continue
            }
            guard let p = item["path"] as? String,
                  let body = item["payload"] as? [String: Any] else { continue }
            do {
                _ = try postJson(cfg: cfg, path: p, payload: body)
            } catch {
                remaining.append(item)
                stopped = true
            }
        }
        lock.lock()
        writeQueueUnlocked(remaining)
        let cnt = remaining.count
        lock.unlock()
        return cnt
    }

    func clearQueue() {
        lock.lock()
        try? FileManager.default.removeItem(at: queueURL)
        lock.unlock()
    }

    private func readQueueUnlocked() -> [[String: Any]] {
        guard let d = try? Data(contentsOf: queueURL),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else {
            return []
        }
        return arr
    }

    private func writeQueueUnlocked(_ arr: [[String: Any]]) {
        if arr.isEmpty {
            try? FileManager.default.removeItem(at: queueURL)
            return
        }
        if let d = try? JSONSerialization.data(withJSONObject: arr) {
            try? d.write(to: queueURL, options: [.atomic])
        }
    }
}
