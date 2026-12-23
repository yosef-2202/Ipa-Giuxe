import Foundation

/// UDP Port 5051 discovery matching Android APK `LanDiscovery.kt` (`SMARTPARKING_LAN_V2`).
final class LanDiscovery {
    static let udpPort: UInt16 = 5051
    private static let magic = "SMARTPARKING_LAN_V2"

    private let lock = NSLock()
    private var hostTimer: Timer?
    private var discoveredMap: [String: DiscoveredHost] = [:]
    private var listenRunning = false
    private var listenFd: Int32 = -1

    var onHostsUpdated: (([DiscoveredHost]) -> Void)?

    static func getLocalWiFiIp() -> String {
        var address = ""
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return "" }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            guard let ifaAddr = interface.ifa_addr else {
                ptr = interface.ifa_next
                continue
            }
            let addrFamily = ifaAddr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" || name == "en1" || name.hasPrefix("bridge") {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(ifaAddr, socklen_t(ifaAddr.pointee.sa_len),
                                &hostname, socklen_t(hostname.count),
                                nil, socklen_t(0), NI_NUMERICHOST)
                    let ip = String(cString: hostname)
                    if !ip.isEmpty && !ip.hasPrefix("127.") {
                        address = ip
                        if name == "en0" { break }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return address
    }

    static func getBroadcastAddress(for ip: String) -> String {
        let parts = ip.split(separator: ".")
        if parts.count == 4 {
            return "\(parts[0]).\(parts[1]).\(parts[2]).255"
        }
        return "255.255.255.255"
    }

    private func sendUdpJson(_ dict: [String: Any], to ip: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        if fd < 0 { return }
        defer { close(fd) }
        var broadcast: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.udpPort.bigEndian
        inet_pton(AF_INET, ip, &addr.sin_addr)

        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            withUnsafePointer(to: &addr) { aPtr in
                aPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    _ = sendto(fd, ptr, data.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    func startHostBeacon(provider: @escaping () -> [String: Any]) {
        stopHostBeacon()
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let ip = Self.getLocalWiFiIp()
            guard !ip.isEmpty else { return }
            var obj = provider()
            obj["magic"] = Self.magic
            obj["type"] = "HOST_ANNOUNCE"
            obj["ip"] = ip
            self.sendUdpJson(obj, to: Self.getBroadcastAddress(for: ip))
            self.sendUdpJson(obj, to: "255.255.255.255")
        }
        RunLoop.main.add(timer, forMode: .common)
        hostTimer = timer
        timer.fire()
    }

    func stopHostBeacon() {
        hostTimer?.invalidate()
        hostTimer = nil
    }

    func scanForHostsOnce(myStationId: String) {
        let probe: [String: Any] = [
            "magic": Self.magic,
            "type": "PROBE",
            "station_id": myStationId
        ]
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let ip = Self.getLocalWiFiIp()
            if !ip.isEmpty {
                self.sendUdpJson(probe, to: Self.getBroadcastAddress(for: ip))
            }
            self.sendUdpJson(probe, to: "255.255.255.255")
        }
        startListenerIfNeeded(myStationId: myStationId)
    }

    func startListenerIfNeeded(myStationId: String) {
        lock.lock()
        if listenRunning {
            lock.unlock()
            return
        }
        listenRunning = true
        lock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            if fd < 0 {
                self.lock.lock(); self.listenRunning = false; self.lock.unlock()
                return
            }
            self.listenFd = fd
            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var reusePort: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &reusePort, socklen_t(MemoryLayout<Int32>.size))

            var tv = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = Self.udpPort.bigEndian
            addr.sin_addr.s_addr = INADDR_ANY.bigEndian

            let bindRes = withUnsafePointer(to: &addr) { aPtr in
                aPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bindRes < 0 {
                close(fd)
                self.listenFd = -1
                self.lock.lock(); self.listenRunning = false; self.lock.unlock()
                return
            }

            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                self.lock.lock()
                let keep = self.listenRunning
                self.lock.unlock()
                if !keep { break }

                var srcAddr = sockaddr_in()
                var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &srcAddr) { aPtr in
                    aPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        recvfrom(fd, &buf, buf.count, 0, saPtr, &srcLen)
                    }
                }
                if n <= 0 { continue }
                let data = Data(buf.prefix(n))
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      "\(obj["magic"] ?? "")" == Self.magic,
                      "\(obj["type"] ?? "")".uppercased() == "HOST_ANNOUNCE" else { continue }
                let sid = "\(obj["station_id"] ?? "")".trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if sid.isEmpty || sid == myStationId.uppercased() { continue }
                var srcIpBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &srcAddr.sin_addr, &srcIpBuf, socklen_t(INET_ADDRSTRLEN))
                let senderIp = String(cString: srcIpBuf)
                let hostIp = "\(obj["ip"] ?? senderIp)".trimmingCharacters(in: .whitespacesAndNewlines)
                if hostIp.isEmpty || hostIp == "127.0.0.1" { continue }

                let host = DiscoveredHost(
                    stationId: sid,
                    deviceName: "\(obj["device_name"] ?? sid)",
                    ip: hostIp,
                    port: (obj["port"] as? NSNumber)?.intValue ?? 5050,
                    activeCount: (obj["active_count"] as? NSNumber)?.intValue ?? 0,
                    clientCount: (obj["client_count"] as? NSNumber)?.intValue ?? 0,
                    queuePending: (obj["queue_pending"] as? NSNumber)?.intValue ?? 0,
                    isPc: (obj["is_pc"] as? Bool) == true,
                    apiState: "\(obj["api_state"] ?? "LOCAL_READY")",
                    ftpOk: (obj["ftp_ok"] as? Bool) == true,
                    lastSeenMs: Int64(Date().timeIntervalSince1970 * 1000)
                )
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                self.lock.lock()
                self.discoveredMap[sid] = host
                self.discoveredMap = self.discoveredMap.filter { nowMs - $0.value.lastSeenMs <= 15_000 }
                let list = Array(self.discoveredMap.values).sorted { $0.stationId < $1.stationId }
                self.lock.unlock()
                DispatchQueue.main.async { [weak self] in
                    self?.onHostsUpdated?(list)
                }
            }
            close(fd)
            self.listenFd = -1
        }
    }

    func stopListener() {
        lock.lock()
        listenRunning = false
        lock.unlock()
        if listenFd >= 0 {
            close(listenFd)
            listenFd = -1
        }
    }
}
