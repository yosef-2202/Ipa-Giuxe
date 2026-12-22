import Foundation
import Network

/// Lightweight native Apple NWListener HTTP/1.1 LAN Host Server (port 5050)
/// allowing Android APK / PC / other iPhones on the same WiFi to connect and sync.
final class LanHostServer {
    private let queue = DispatchQueue(label: "com.tbgroup.smartparking.lanhost")
    private var listener: NWListener?
    private let lock = NSLock()

    private var approved: [String: (client: ConnectedLanClient, token: String)] = [:]
    private var pending: [String: PendingLanRequest] = [:]
    private var pttMessages: [[String: Any]] = []
    private var pttSeq = 0

    var onSecurityChanged: (([PendingLanRequest], [ConnectedLanClient]) -> Void)?
    var onStatusRequest: (() -> [String: Any])?
    var onCheckTicket: ((String) -> [String: Any])?
    var onActionRequest: ((String, [String: Any]) -> [String: Any])?
    var onLookupRequest: ((String, String, String) -> [String: Any])?
    var onImageRequest: ((String) -> Data?)?
    var onMembersNamesRequest: (() -> [String: Any])?
    var onVerifyMemberRequest: (([String: Any]) -> [String: Any])?
    var onPttIncoming: ((PttMessage) -> Void)?

    private(set) var isRunning = false
    private(set) var boundPort: Int = 5050

    func start(port: Int = 5050) -> Bool {
        stop()
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(max(1024, min(65535, port)))) else { return false }
        do {
            let l = try NWListener(using: .tcp, on: nwPort)
            boundPort = port
            l.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            l.start(queue: queue)
            listener = l
            isRunning = true
            AppLogBuffer.shared.log("[LAN-HOST] Đang phát cổng \(port)", level: .ok)
            return true
        } catch {
            AppLogBuffer.shared.log("[LAN-HOST-ERR] Không mở được cổng \(port): \(error.localizedDescription)", level: .err)
            return false
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    func approvedCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        return approved.count
    }

    func approveClient(clientId: String) {
        lock.lock()
        if let req = pending.removeValue(forKey: clientId) {
            let tok = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let cli = ConnectedLanClient(
                clientId: req.clientId,
                deviceName: req.deviceName,
                ip: req.ip,
                lastSeenMs: Int64(Date().timeIntervalSince1970 * 1000),
                isWeb: req.isWeb,
                memberId: req.memberId,
                memberVerified: req.memberVerified
            )
            approved[clientId] = (cli, tok)
        }
        lock.unlock()
        emitSecurity()
    }

    func rejectClient(clientId: String) {
        lock.lock()
        pending.removeValue(forKey: clientId)
        lock.unlock()
        emitSecurity()
    }

    func kickClient(clientId: String) {
        lock.lock()
        approved.removeValue(forKey: clientId)
        lock.unlock()
        emitSecurity()
    }

    private func emitSecurity() {
        lock.lock()
        let p = Array(pending.values)
        let a = approved.values.map { $0.client }
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.onSecurityChanged?(p, a)
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveFullRequest(conn: conn, buffer: Data())
    }

    private func receiveFullRequest(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self = self else { conn.cancel(); return }
            if error != nil { conn.cancel(); return }
            var acc = buffer
            if let c = content { acc.append(c) }
            let sep = Data("\r\n\r\n".utf8)
            if let r = acc.range(of: sep) {
                let headerStr = String(data: acc.subdata(in: 0..<r.lowerBound), encoding: .utf8) ?? ""
                let bodyStart = r.upperBound
                var contentLen = 0
                for line in headerStr.split(separator: "\r\n") {
                    let low = line.lowercased()
                    if low.hasPrefix("content-length:") {
                        contentLen = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0
                    }
                }
                if acc.count - bodyStart >= contentLen || isComplete {
                    let body = acc.subdata(in: bodyStart..<min(acc.count, bodyStart + max(0, contentLen)))
                    self.dispatchHttp(headerStr: headerStr, body: body, conn: conn)
                    return
                }
            }
            if isComplete || acc.count > 4 * 1024 * 1024 {
                conn.cancel()
                return
            }
            self.receiveFullRequest(conn: conn, buffer: acc)
        }
    }

    private func dispatchHttp(headerStr: String, body: Data, conn: NWConnection) {
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let reqLine = lines.first else { conn.cancel(); return }
        let parts = reqLine.split(separator: " ")
        guard parts.count >= 2 else { conn.cancel(); return }
        let method = String(parts[0]).uppercased()
        let fullPath = String(parts[1])
        let comps = URLComponents(string: "http://local\(fullPath)")
        let path = comps?.path ?? fullPath
        var query: [String: String] = [:]
        comps?.queryItems?.forEach { query[$0.name] = $0.value ?? "" }

        var headers: [String: String] = [:]
        for ln in lines.dropFirst() {
            if let colon = ln.firstIndex(of: ":") {
                let k = String(ln[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let v = String(ln[ln.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        let clientId = headers["x-client-id"] ?? ""
        let rawName = headers["x-client-name"] ?? clientId
        let clientName = rawName.removingPercentEncoding ?? rawName
        let token = headers["x-client-token"] ?? ""
        let jsonBody = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        let remoteIp: String
        if case let .hostPort(host, _) = conn.endpoint {
            remoteIp = "\(host)"
        } else {
            remoteIp = "LAN"
        }

        // Public endpoints (no token needed)
        switch (method, path) {
        case ("POST", "/lan/request_join"):
            let cid = "\(jsonBody["client_id"] ?? clientId)".trimmingCharacters(in: .whitespacesAndNewlines)
            let dname = "\(jsonBody["device_name"] ?? clientName)".trimmingCharacters(in: .whitespacesAndNewlines)
            if cid.isEmpty {
                sendJson(conn, status: 400, obj: ["ok": false, "error": "Thiếu client_id"])
                return
            }
            lock.lock()
            if let ex = approved[cid] {
                lock.unlock()
                sendJson(conn, status: 200, obj: ["ok": true, "status": "APPROVED", "token": ex.token])
                return
            }
            pending[cid] = PendingLanRequest(
                clientId: cid,
                deviceName: dname.isEmpty ? cid : dname,
                ip: remoteIp,
                memberId: (jsonBody["member_id"] as? NSNumber)?.intValue ?? 0,
                memberVerified: (jsonBody["member_verified"] as? NSNumber)?.intValue == 1
            )
            lock.unlock()
            emitSecurity()
            sendJson(conn, status: 200, obj: ["ok": true, "status": "PENDING"])
            return
        case ("GET", "/lan/members_names"):
            sendJson(conn, status: 200, obj: onMembersNamesRequest?() ?? ["ok": true, "members": []])
            return
        case ("POST", "/lan/verify_member"):
            sendJson(conn, status: 200, obj: onVerifyMemberRequest?(jsonBody) ?? ["ok": false])
            return
        default:
            break
        }

        // Auth guard for protected /lan/* endpoints
        lock.lock()
        let entry = approved[clientId]
        let okAuth = (entry != nil && entry!.token == token)
        if okAuth, var rec = entry {
            rec.client.lastSeenMs = Int64(Date().timeIntervalSince1970 * 1000)
            approved[clientId] = rec
        }
        lock.unlock()
        guard okAuth else {
            sendJson(conn, status: 403, obj: ["ok": false, "status": "UNAUTHORIZED", "error": "Chưa được Máy chủ duyệt kết nối"])
            return
        }

        switch (method, path) {
        case ("GET", "/lan/status"):
            sendJson(conn, status: 200, obj: onStatusRequest?() ?? ["ok": true])
        case ("GET", "/lan/check_ticket"):
            sendJson(conn, status: 200, obj: onCheckTicket?(query["code"] ?? "") ?? ["ok": false])
        case ("GET", "/lan/lookup"):
            sendJson(conn, status: 200, obj: onLookupRequest?(query["q"] ?? "", query["date"] ?? "", query["status"] ?? "ALL") ?? ["ok": true, "items": []])
        case ("GET", "/lan/image"):
            if let data = onImageRequest?(query["path"] ?? ""), !data.isEmpty {
                sendRaw(conn, status: 200, contentType: "image/jpeg", data: data)
            } else {
                sendJson(conn, status: 404, obj: ["ok": false])
            }
        case ("POST", "/lan/ptt_send"):
            lock.lock()
            pttSeq += 1
            var rec = jsonBody
            rec["seq"] = pttSeq
            pttMessages.append(rec)
            if pttMessages.count > 40 { pttMessages.removeFirst() }
            lock.unlock()
            if let b64 = jsonBody["audio_b64"] as? String, let audio = Data(base64Encoded: b64) {
                let msg = PttMessage(
                    msgId: "\(jsonBody["msg_id"] ?? UUID().uuidString)",
                    senderId: "\(jsonBody["sender_id"] ?? clientId)",
                    senderName: "\(jsonBody["sender_name"] ?? clientName)",
                    targetId: "\(jsonBody["target_id"] ?? "ALL")",
                    durationMs: (jsonBody["duration_ms"] as? NSNumber)?.intValue ?? 0,
                    adpcmBytes: audio,
                    viaTier: "LAN"
                )
                DispatchQueue.main.async { [weak self] in self?.onPttIncoming?(msg) }
            }
            sendJson(conn, status: 200, obj: ["ok": true, "target_in_lan": true])
        case ("GET", "/lan/ptt_poll"):
            let since = Int(query["since"] ?? "0") ?? 0
            lock.lock()
            let items = pttMessages.filter { (($0["seq"] as? Int) ?? 0) > since }
            let latest = pttSeq
            lock.unlock()
            sendJson(conn, status: 200, obj: ["ok": true, "latest_seq": latest, "messages": items])
        default:
            if method == "POST" {
                sendJson(conn, status: 200, obj: onActionRequest?(path, jsonBody) ?? ["ok": true])
            } else {
                sendJson(conn, status: 404, obj: ["ok": false, "error": "Not found"])
            }
        }
    }

    private func sendJson(_ conn: NWConnection, status: Int, obj: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        sendRaw(conn, status: status, contentType: "application/json; charset=utf-8", data: data)
    }

    private func sendRaw(_ conn: NWConnection, status: Int, contentType: String, data: Data) {
        let statusText = status == 200 ? "OK" : (status == 403 ? "Forbidden" : (status == 404 ? "Not Found" : "Error"))
        let hdr = "HTTP/1.1 \(status) \(statusText)\r\nContent-Type: \(contentType)\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        var resp = Data(hdr.utf8)
        resp.append(data)
        conn.send(content: resp, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}
