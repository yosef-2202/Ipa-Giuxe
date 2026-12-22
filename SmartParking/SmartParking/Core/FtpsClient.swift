import Foundation
import CFNetwork

/// Native Apple CFStream Explicit FTPS client (AUTH TLS + PROT P + PASV + AES-256-GCM via FtpCrypto).
/// Zero external libraries — compiles cleanly on Xcode / Codemagic.
final class FtpsClient {
    private let lock = NSLock()
    private var config: AppConfig
    private(set) var lastError: String = ""

    init(config: AppConfig) {
        self.config = config
    }

    func updateConfig(_ newConfig: AppConfig) {
        lock.lock()
        config = newConfig
        lock.unlock()
    }

    private func currentConfig() -> AppConfig {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    private func makeStreamPair(host: String, port: Int, enableTlsImmediately: Bool) throws -> (InputStream, OutputStream) {
        var readUnmanaged: Unmanaged<CFReadStream>?
        var writeUnmanaged: Unmanaged<CFWriteStream>?
        CFStreamCreatePairWithSocketToHost(nil, host as CFString, UInt32(port), &readUnmanaged, &writeUnmanaged)
        guard let inS = readUnmanaged?.takeRetainedValue(),
              let outS = writeUnmanaged?.takeRetainedValue() else {
            throw NSError(domain: "FTPS", code: -1, userInfo: [NSLocalizedDescriptionKey: "Không tạo được socket FTPS"])
        }
        let inp = inS as InputStream
        let out = outS as OutputStream
        if enableTlsImmediately {
            enableTls(on: inp, out: out)
        }
        inp.open()
        out.open()
        return (inp, out)
    }

    private func enableTls(on inp: InputStream, out: OutputStream) {
        let sslSettings: [String: Any] = [
            kCFStreamSSLValidatesCertificateChain as String: false,
            kCFStreamSSLPeerName as String: kCFNull as Any
        ]
        inp.setProperty(StreamSocketSecurityLevel.negotiatedSSL, forKey: .socketSecurityLevelKey)
        out.setProperty(StreamSocketSecurityLevel.negotiatedSSL, forKey: .socketSecurityLevelKey)
        CFReadStreamSetProperty(inp, CFStreamPropertyKey(kCFStreamPropertySSLSettings), sslSettings as CFDictionary)
        CFWriteStreamSetProperty(out, CFStreamPropertyKey(kCFStreamPropertySSLSettings), sslSettings as CFDictionary)
    }

    private func waitReadable(_ inp: InputStream, timeoutSec: TimeInterval = 12) -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSec)
        while Date() < deadline {
            if inp.hasBytesAvailable { return true }
            if inp.streamStatus == .error || inp.streamStatus == .closed || inp.streamStatus == .atEnd {
                return false
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return false
    }

    private func readResponse(_ inp: InputStream, timeoutSec: TimeInterval = 12) throws -> (Int, String) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var text = ""
        let deadline = Date().addingTimeInterval(timeoutSec)
        while Date() < deadline {
            if !inp.hasBytesAvailable {
                if inp.streamStatus == .error || inp.streamStatus == .closed || inp.streamStatus == .atEnd {
                    break
                }
                Thread.sleep(forTimeInterval: 0.02)
                continue
            }
            let n = inp.read(&buffer, maxLength: buffer.count)
            if n < 0 {
                throw inp.streamError ?? NSError(domain: "FTPS", code: -2, userInfo: [NSLocalizedDescriptionKey: "Lỗi đọc FTPS"])
            }
            if n == 0 { break }
            text += String(bytes: buffer[0..<n], encoding: .utf8) ?? String(decoding: buffer[0..<n], as: UTF8.self)
            let lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map { String($0) }
            if let last = lines.last, last.count >= 4 {
                let prefix = String(last.prefix(3))
                let sep = last[last.index(last.startIndex, offsetBy: 3)]
                if sep == " ", let code = Int(prefix) {
                    return (code, text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
        throw NSError(domain: "FTPS", code: -3, userInfo: [NSLocalizedDescriptionKey: "FTPS timeout phản hồi"])
    }

    private func sendCmd(_ cmd: String, inp: InputStream, out: OutputStream, expect: Set<Int>? = nil) throws -> (Int, String) {
        let data = Array((cmd + "\r\n").utf8)
        let deadline = Date().addingTimeInterval(10)
        var written = 0
        while written < data.count && Date() < deadline {
            if !out.hasSpaceAvailable {
                Thread.sleep(forTimeInterval: 0.015)
                continue
            }
            let n = data.withUnsafeBytes { raw in
                guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
                return out.write(ptr.advanced(by: written), maxLength: data.count - written)
            }
            if n < 0 {
                throw out.streamError ?? NSError(domain: "FTPS", code: -4, userInfo: [NSLocalizedDescriptionKey: "Lỗi gửi lệnh FTPS"])
            }
            written += n
        }
        let (code, msg) = try readResponse(inp)
        if let exp = expect, !exp.contains(code) {
            throw NSError(domain: "FTPS", code: code, userInfo: [NSLocalizedDescriptionKey: "FTPS \(cmd): \(msg)"])
        }
        return (code, msg)
    }

    private func parsePasv(_ msg: String) throws -> (String, Int) {
        guard let start = msg.firstIndex(of: "("), let end = msg.firstIndex(of: ")"), start < end else {
            throw NSError(domain: "FTPS", code: -5, userInfo: [NSLocalizedDescriptionKey: "Không parse được PASV: \(msg)"])
        }
        let inner = msg[msg.index(after: start)..<end]
        let nums = inner.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count == 6 else {
            throw NSError(domain: "FTPS", code: -6, userInfo: [NSLocalizedDescriptionKey: "PASV sai định dạng"])
        }
        let host = "\(nums[0]).\(nums[1]).\(nums[2]).\(nums[3])"
        let port = nums[4] * 256 + nums[5]
        return (host, port)
    }

    private func withSession<T>(_ block: (InputStream, OutputStream, AppConfig) throws -> T) throws -> T {
        let cfg = currentConfig()
        let (inp, out) = try makeStreamPair(host: cfg.ftpHost, port: cfg.ftpPort, enableTlsImmediately: false)
        defer {
            inp.close()
            out.close()
        }
        let (greetCode, greetMsg) = try readResponse(inp)
        guard (200...299).contains(greetCode) else {
            throw NSError(domain: "FTPS", code: greetCode, userInfo: [NSLocalizedDescriptionKey: greetMsg])
        }
        if cfg.ftpUseTls {
            _ = try sendCmd("AUTH TLS", inp: inp, out: out, expect: [234])
            enableTls(on: inp, out: out)
        }
        let (uCode, uMsg) = try sendCmd("USER \(cfg.ftpUser)", inp: inp, out: out)
        if uCode == 331 {
            _ = try sendCmd("PASS \(cfg.ftpPass)", inp: inp, out: out, expect: [230])
        } else if uCode != 230 {
            throw NSError(domain: "FTPS", code: uCode, userInfo: [NSLocalizedDescriptionKey: uMsg])
        }
        if cfg.ftpUseTls {
            _ = try sendCmd("PBSZ 0", inp: inp, out: out, expect: [200])
            _ = try sendCmd("PROT P", inp: inp, out: out, expect: [200])
        }
        _ = try sendCmd("TYPE I", inp: inp, out: out, expect: [200])
        return try block(inp, out, cfg)
    }

    private func ensureDir(_ remoteDir: String, inp: InputStream, out: OutputStream, create: Bool) throws {
        let parts = remoteDir.trimmingCharacters(in: CharacterSet(charactersIn: "/")).split(separator: "/").map { String($0) }
        _ = try sendCmd("CWD /", inp: inp, out: out, expect: [250])
        for p in parts {
            let (code, _) = try sendCmd("CWD \(p)", inp: inp, out: out)
            if code != 250 {
                if !create {
                    throw NSError(domain: "FTPS", code: 550, userInfo: [NSLocalizedDescriptionKey: "Không thấy thư mục \(remoteDir)"])
                }
                _ = try? sendCmd("MKD \(p)", inp: inp, out: out)
                _ = try sendCmd("CWD \(p)", inp: inp, out: out, expect: [250])
            }
        }
    }

    func ping() -> (Bool, String) {
        do {
            try withSession { inp, out, _ in
                _ = try sendCmd("NOOP", inp: inp, out: out, expect: [200])
                _ = try? sendCmd("QUIT", inp: inp, out: out)
            }
            lock.lock(); lastError = ""; lock.unlock()
            return (true, "FTPS OK")
        } catch {
            let msg = error.localizedDescription
            lock.lock(); lastError = msg; lock.unlock()
            return (false, msg)
        }
    }

    func uploadEncrypted(remoteDir: String, filename: String, rawBytes: Data) throws {
        let encrypted = FtpCrypto.encryptForFtp(rawBytes)
        try withSession { inp, out, cfg in
            try ensureDir(remoteDir, inp: inp, out: out, create: true)
            let (_, pasvMsg) = try sendCmd("PASV", inp: inp, out: out, expect: [227])
            let (dHost, dPort) = try parsePasv(pasvMsg)
            let (dIn, dOut) = try makeStreamPair(host: dHost, port: dPort, enableTlsImmediately: cfg.ftpUseTls)
            defer { dIn.close(); dOut.close() }

            let (storCode, storMsg) = try sendCmd("STOR \(filename)", inp: inp, out: out)
            guard storCode == 125 || storCode == 150 else {
                throw NSError(domain: "FTPS", code: storCode, userInfo: [NSLocalizedDescriptionKey: storMsg])
            }

            let arr = [UInt8](encrypted)
            var sent = 0
            let deadline = Date().addingTimeInterval(20)
            while sent < arr.count && Date() < deadline {
                if !dOut.hasSpaceAvailable {
                    Thread.sleep(forTimeInterval: 0.015)
                    continue
                }
                let n = arr.withUnsafeBytes { raw in
                    guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
                    return dOut.write(ptr.advanced(by: sent), maxLength: arr.count - sent)
                }
                if n < 0 {
                    throw dOut.streamError ?? NSError(domain: "FTPS", code: -7, userInfo: [NSLocalizedDescriptionKey: "Lỗi ghi ảnh FTPS"])
                }
                sent += n
            }
            dOut.close()
            dIn.close()
            let (doneCode, doneMsg) = try readResponse(inp)
            guard (200...299).contains(doneCode) else {
                throw NSError(domain: "FTPS", code: doneCode, userInfo: [NSLocalizedDescriptionKey: doneMsg])
            }
            _ = try? sendCmd("QUIT", inp: inp, out: out)
        }
        lock.lock(); lastError = ""; lock.unlock()
    }

    func downloadDecrypted(relPath: String) throws -> Data? {
        let clean = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = clean.split(separator: "/").map { String($0) }
        guard let fname = parts.last, !fname.isEmpty else { return nil }
        let cfg = currentConfig()
        let remoteDir: String
        if parts.first == "active" {
            remoteDir = cfg.ftpActiveDir
        } else if parts.first == "history", parts.count >= 3 {
            remoteDir = "\(cfg.ftpHistoryDir)/\(parts[1])"
        } else {
            remoteDir = cfg.ftpHistoryDir
        }

        return try withSession { inp, out, cfg in
            try ensureDir(remoteDir, inp: inp, out: out, create: false)
            let (_, pasvMsg) = try sendCmd("PASV", inp: inp, out: out, expect: [227])
            let (dHost, dPort) = try parsePasv(pasvMsg)
            let (dIn, dOut) = try makeStreamPair(host: dHost, port: dPort, enableTlsImmediately: cfg.ftpUseTls)
            defer { dIn.close(); dOut.close() }

            let (rCode, rMsg) = try sendCmd("RETR \(fname)", inp: inp, out: out)
            if rCode == 550 { return nil }
            guard rCode == 125 || rCode == 150 else {
                throw NSError(domain: "FTPS", code: rCode, userInfo: [NSLocalizedDescriptionKey: rMsg])
            }

            var buf = [UInt8](repeating: 0, count: 8192)
            var result = Data()
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if !dIn.hasBytesAvailable {
                    if dIn.streamStatus == .atEnd || dIn.streamStatus == .closed || dIn.streamStatus == .error { break }
                    Thread.sleep(forTimeInterval: 0.015)
                    continue
                }
                let n = dIn.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                result.append(contentsOf: buf[0..<n])
            }
            dIn.close()
            dOut.close()
            _ = try? readResponse(inp, timeoutSec: 5)
            _ = try? sendCmd("QUIT", inp: inp, out: out)
            return result.isEmpty ? nil : FtpCrypto.decryptFromFtp(result)
        }
    }

    func deleteActive(ticketCode: String) {
        let tc = ticketCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        try? withSession { inp, out, cfg in
            try ensureDir(cfg.ftpActiveDir, inp: inp, out: out, create: false)
            _ = try? sendCmd("DELE \(tc).jpg", inp: inp, out: out)
            _ = try? sendCmd("QUIT", inp: inp, out: out)
        }
    }

    func listFileNames(remoteDir: String) throws -> [String] {
        return try withSession { inp, out, cfg in
            do {
                try ensureDir(remoteDir, inp: inp, out: out, create: false)
            } catch {
                return []
            }
            let (_, pasvMsg) = try sendCmd("PASV", inp: inp, out: out, expect: [227])
            let (dHost, dPort) = try parsePasv(pasvMsg)
            let (dIn, dOut) = try makeStreamPair(host: dHost, port: dPort, enableTlsImmediately: cfg.ftpUseTls)
            defer { dIn.close(); dOut.close() }

            let (code, _) = try sendCmd("NLST", inp: inp, out: out)
            guard code == 125 || code == 150 else { return [] }
            var buf = [UInt8](repeating: 0, count: 4096)
            var result = Data()
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline {
                if !dIn.hasBytesAvailable {
                    if dIn.streamStatus == .atEnd || dIn.streamStatus == .closed || dIn.streamStatus == .error { break }
                    Thread.sleep(forTimeInterval: 0.015)
                    continue
                }
                let n = dIn.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                result.append(contentsOf: buf[0..<n])
            }
            dIn.close()
            dOut.close()
            _ = try? readResponse(inp, timeoutSec: 5)
            _ = try? sendCmd("QUIT", inp: inp, out: out)
            let text = String(data: result, encoding: .utf8) ?? ""
            return text.split(whereSeparator: { $0 == "\r" || $0 == "\n" })
                .map { URL(fileURLWithPath: String($0)).lastPathComponent }
                .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        }
    }

    func downloadRawDecrypted(remoteDir: String, filename: String) throws -> Data? {
        return try withSession { inp, out, cfg in
            try ensureDir(remoteDir, inp: inp, out: out, create: false)
            let (_, pasvMsg) = try sendCmd("PASV", inp: inp, out: out, expect: [227])
            let (dHost, dPort) = try parsePasv(pasvMsg)
            let (dIn, dOut) = try makeStreamPair(host: dHost, port: dPort, enableTlsImmediately: cfg.ftpUseTls)
            defer { dIn.close(); dOut.close() }

            let (rCode, _) = try sendCmd("RETR \(filename)", inp: inp, out: out)
            if rCode == 550 { return nil }
            guard rCode == 125 || rCode == 150 else { return nil }

            var buf = [UInt8](repeating: 0, count: 8192)
            var result = Data()
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if !dIn.hasBytesAvailable {
                    if dIn.streamStatus == .atEnd || dIn.streamStatus == .closed || dIn.streamStatus == .error { break }
                    Thread.sleep(forTimeInterval: 0.015)
                    continue
                }
                let n = dIn.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                result.append(contentsOf: buf[0..<n])
            }
            dIn.close()
            dOut.close()
            _ = try? readResponse(inp, timeoutSec: 5)
            _ = try? sendCmd("QUIT", inp: inp, out: out)
            return result.isEmpty ? nil : FtpCrypto.decryptFromFtp(result)
        }
    }

    func deleteFile(remoteDir: String, filename: String) {
        try? withSession { inp, out, _ in
            try ensureDir(remoteDir, inp: inp, out: out, create: false)
            _ = try? sendCmd("DELE \(filename)", inp: inp, out: out)
            _ = try? sendCmd("QUIT", inp: inp, out: out)
        }
    }

    func removeEmptyDir(remoteDir: String) {
        try? withSession { inp, out, _ in
            _ = try? sendCmd("CWD /", inp: inp, out: out)
            _ = try? sendCmd("RMD \(remoteDir)", inp: inp, out: out)
            _ = try? sendCmd("QUIT", inp: inp, out: out)
        }
    }
}
