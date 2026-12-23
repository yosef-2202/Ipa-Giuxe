import Foundation
import CommonCrypto

final class TrustAllSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    let allowRedirects: Bool

    init(allowRedirects: Bool = false) {
        self.allowRedirects = allowRedirects
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(allowRedirects ? request : nil)
    }
}

final class InfinityFreeClient {
    private let lock = NSLock()
    private var baseUrl: String
    private var apiKey: String
    private var hasCookie = false
    private var testCookie: String?
    private var resolvedBaseUrl: String?
    private(set) var lastPingMs: Int64 = -1

    var svProxyHandler: ((String, String, [String: String]?, [String: Any]?) -> [String: Any]?)?

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg, delegate: TrustAllSessionDelegate(allowRedirects: false), delegateQueue: nil)
    }()

    init(baseUrl: String, apiKey: String) {
        self.baseUrl = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func updateCredentials(baseUrl: String, apiKey: String) {
        let u = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        if u != self.baseUrl || k != self.apiKey {
            self.baseUrl = u
            self.apiKey = k
            self.hasCookie = false
            self.testCookie = nil
            self.resolvedBaseUrl = nil
        }
        lock.unlock()
    }

    private func hexToBytes(_ hex: String) -> Data {
        var data = Data()
        var chars = Array(hex)
        if chars.count % 2 != 0 { chars.insert("0", at: 0) }
        var i = 0
        while i + 1 < chars.count {
            let pair = String([chars[i], chars[i + 1]])
            if let b = UInt8(pair, radix: 16) {
                data.append(b)
            }
            i += 2
        }
        return data
    }

    private func bytesToHex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private func solveChallenge(html: String) -> Bool {
        guard let rx = try? NSRegularExpression(pattern: #"toNumbers\("([0-9a-fA-F]{32})"\)"#, options: []) else {
            return false
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = rx.matches(in: html, options: [], range: range).compactMap { m -> String? in
            guard let r = Range(m.range(at: 1), in: html) else { return nil }
            return String(html[r])
        }
        guard matches.count >= 3 else { return false }

        let keyData = hexToBytes(matches[0])
        let ivData = hexToBytes(matches[1])
        let cipherData = hexToBytes(matches[2])
        guard keyData.count == 16, ivData.count == 16, !cipherData.isEmpty else { return false }

        var outData = Data(count: cipherData.count + kCCBlockSizeAES128)
        let outCapacity = outData.count
        var outLength: size_t = 0
        let status = outData.withUnsafeMutableBytes { outBytes in
            cipherData.withUnsafeBytes { cBytes in
                keyData.withUnsafeBytes { kBytes in
                    ivData.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(0), // CBC, NoPadding
                            kBytes.baseAddress,
                            keyData.count,
                            ivBytes.baseAddress,
                            cBytes.baseAddress,
                            cipherData.count,
                            outBytes.baseAddress,
                            outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return false }
        outData.count = outLength
        lock.lock()
        testCookie = bytesToHex(outData)
        hasCookie = true
        lock.unlock()
        return true
    }

    private func syncDataTask(_ req: URLRequest) throws -> (Data, HTTPURLResponse?) {
        let sem = DispatchSemaphore(value: 0)
        var outData = Data()
        var outResp: HTTPURLResponse?
        var outErr: Error?
        let task = session.dataTask(with: req) { data, resp, err in
            outData = data ?? Data()
            outResp = resp as? HTTPURLResponse
            outErr = err
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 14)
        if let e = outErr { throw e }
        return (outData, outResp)
    }

    private func applyHeaders(_ req: inout URLRequest) {
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue(AppConfig.compatPlatform, forHTTPHeaderField: "X-App-Platform")
        req.setValue(AppConfig.compatVersion, forHTTPHeaderField: "X-App-Version")
        lock.lock()
        let ck = testCookie
        lock.unlock()
        if let ck = ck, !ck.isEmpty {
            req.setValue("__test=\(ck)", forHTTPHeaderField: "Cookie")
        }
    }

    private func formEncode(_ pairs: [(String, String)]) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let body = pairs.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }

    private func ensureCookie(forceRefresh: Bool = false) {
        lock.lock()
        let already = hasCookie
        let rawBase = resolvedBaseUrl ?? baseUrl
        let key = apiKey
        lock.unlock()
        if already && !forceRefresh { return }
        guard var comps = URLComponents(string: rawBase) else { return }
        comps.queryItems = [
            URLQueryItem(name: "action", value: "ping"),
            URLQueryItem(name: "api_key", value: key)
        ]
        guard var curUrl = comps.url else { return }
        for _ in 0..<4 {
            var req = URLRequest(url: curUrl)
            req.httpMethod = "GET"
            applyHeaders(&req)
            guard let (data, resp) = try? syncDataTask(req) else { return }
            if let r = resp, (300...399).contains(r.statusCode),
               let loc = r.value(forHTTPHeaderField: "Location"),
               let next = URL(string: loc, relativeTo: curUrl)?.absoluteURL {
                curUrl = next
                if var nc = URLComponents(url: next, resolvingAgainstBaseURL: false) {
                    nc.query = nil
                    if let clean = nc.url?.absoluteString {
                        lock.lock()
                        resolvedBaseUrl = clean
                        lock.unlock()
                    }
                }
                continue
            }
            let text = String(data: data, encoding: .utf8) ?? ""
            if text.contains("__test") || text.contains("aes.js") || text.contains("slowAES") {
                _ = solveChallenge(html: text)
            } else {
                lock.lock()
                hasCookie = true
                lock.unlock()
            }
            return
        }
    }

    func request(
        action: String,
        method: String = "POST",
        params: [String: String]? = nil,
        payload: [String: Any]? = nil
    ) throws -> [String: Any] {
        // Route non-core actions through SV Relay hub when online
        if !["ping", "sync_state", "vehicle_in", "vehicle_out"].contains(action),
           let handler = svProxyHandler {
            let t0 = Date().timeIntervalSince1970
            if let proxied = handler(action, method, params, payload) {
                lastPingMs = max(1, Int64((Date().timeIntervalSince1970 - t0) * 1000))
                return proxied
            }
        }

        ensureCookie(forceRefresh: false)

        var lastErr: Error?
        for attempt in 0..<3 {
            lock.lock()
            let activeBase = resolvedBaseUrl ?? baseUrl
            let key = apiKey
            lock.unlock()

            guard var comps = URLComponents(string: activeBase) else {
                throw NSError(domain: "API", code: -1, userInfo: [NSLocalizedDescriptionKey: "API URL không hợp lệ"])
            }
            var qItems: [URLQueryItem] = [
                URLQueryItem(name: "action", value: action),
                URLQueryItem(name: "api_key", value: key),
                URLQueryItem(name: "client_platform", value: AppConfig.compatPlatform),
                URLQueryItem(name: "client_ver", value: AppConfig.compatVersion)
            ]
            if attempt > 0 {
                qItems.append(URLQueryItem(name: "i", value: "\(attempt)"))
            }
            if method.uppercased() == "GET", let p = params {
                for (k, v) in p { qItems.append(URLQueryItem(name: k, value: v)) }
            }
            comps.queryItems = qItems
            guard var curUrl = comps.url else {
                throw NSError(domain: "API", code: -2, userInfo: [NSLocalizedDescriptionKey: "Không tạo được URL API"])
            }

            let t0 = Date().timeIntervalSince1970
            var bodyStr = ""
            var statusCode = 0
            do {
                for _ in 0..<4 {
                    var req = URLRequest(url: curUrl)
                    req.httpMethod = method.uppercased()
                    if method.uppercased() != "GET" {
                        var formPairs: [(String, String)] = [
                            ("api_key", key),
                            ("action", action),
                            ("client_platform", AppConfig.compatPlatform),
                            ("client_ver", AppConfig.compatVersion)
                        ]
                        let payloadObj = payload ?? [:]
                        if let pd = try? JSONSerialization.data(withJSONObject: payloadObj),
                           let ps = String(data: pd, encoding: .utf8) {
                            formPairs.append(("payload", ps))
                        } else {
                            formPairs.append(("payload", "{}"))
                        }
                        if let p = params {
                            for (k, v) in p { formPairs.append((k, v)) }
                        }
                        req.httpBody = formEncode(formPairs)
                        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
                    }
                    applyHeaders(&req)
                    let (data, resp) = try syncDataTask(req)
                    statusCode = resp?.statusCode ?? 0
                    if let r = resp, (300...399).contains(r.statusCode),
                       let loc = r.value(forHTTPHeaderField: "Location"),
                       let next = URL(string: loc, relativeTo: curUrl)?.absoluteURL {
                        curUrl = next
                        if var nc = URLComponents(url: next, resolvingAgainstBaseURL: false) {
                            nc.query = nil
                            if let clean = nc.url?.absoluteString {
                                lock.lock()
                                resolvedBaseUrl = clean
                                lock.unlock()
                            }
                        }
                        continue
                    }
                    bodyStr = (String(data: data, encoding: .utf8) ?? "")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines))
                    break
                }
            } catch {
                lastErr = error
                if attempt < 2 {
                    Thread.sleep(forTimeInterval: 0.25 * Double(attempt + 1))
                    continue
                }
                throw error
            }

            lastPingMs = max(1, Int64((Date().timeIntervalSince1970 - t0) * 1000))

            if bodyStr.hasPrefix("{"),
               let jd = bodyStr.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: jd) as? [String: Any] {
                return dict
            }
            if bodyStr.contains("__test") || bodyStr.contains("aes.js") || bodyStr.contains("slowAES") {
                if solveChallenge(html: bodyStr) { continue }
            }
            throw NSError(domain: "API", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(statusCode): \(bodyStr.prefix(80))"])
        }

        if let e = lastErr { throw e }
        throw NSError(domain: "API", code: -3, userInfo: [NSLocalizedDescriptionKey: "Không vượt được bảo vệ API"])
    }
}
