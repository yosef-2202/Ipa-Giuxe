import Foundation
import CoreBluetooth
import CryptoKit

/// Pure Apple CoreBluetooth BLE Mesh compatible with Android APK `BluetoothRelayManager.kt`:
/// - Exact 16-bit Service UUID `0xB916` + GATT Service/TX/RX/Beacon UUIDs.
/// - Exact 15-byte Beacon format & 4B+4B framed JSON/binary packet format.
/// - Operates while app is active in foreground (and opportunistic background).
final class BleMeshManager: NSObject, CBCentralManagerDelegate, CBPeripheralManagerDelegate, CBPeripheralDelegate {
    static let advServiceUUID = CBUUID(string: "0000B916-0000-1000-8000-00805F9B34FB")
    static let gattServiceUUID = CBUUID(string: "7B2C6A10-4B88-4C11-9E1A-536D61727450")
    static let gattTxUUID = CBUUID(string: "7B2C6A11-4B88-4C11-9E1A-536D61727450")
    static let gattRxUUID = CBUUID(string: "7B2C6A12-4B88-4C11-9E1A-536D61727450")
    static let gattBeaconUUID = CBUUID(string: "7B2C6A13-4B88-4C11-9E1A-536D61727450")

    private static let magicByte: UInt8 = 0x53 // 'S'
    private static let protoVer: UInt8 = 0x02
    private static let peerTtlMs: Int64 = 55_000

    private let queue = DispatchQueue(label: "com.tbgroup.smartparking.ble")
    private var central: CBCentralManager?
    private var peripheralMgr: CBPeripheralManager?
    private var txChar: CBMutableCharacteristic?
    private var rxChar: CBMutableCharacteristic?
    private var beaconChar: CBMutableCharacteristic?
    private var gattServiceAdded = false

    private let lock = NSLock()
    private var isRunning = false
    private var myStationId: String
    private var authSecret: String
    private var myUplinkScore: Int = 0
    private var myPendingCount: Int = 0
    private var myIsHostRole: Bool = true
    private var myLanGroupId: Int = 0

    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var peerMap: [String: BlePeerInfo] = [:]
    private var peripheralToStation: [UUID: String] = [:]
    private var rxBuffers: [UUID: Data] = [:]
    private var serverRxBuffers: [UUID: Data] = [:]
    private var subscribedCentrals: [CBCentral] = []
    private var pendingImageCallbacks: [UUID: (Data?) -> Void] = [:]
    private var pendingWrites: [UUID: Data] = [:]
    private var seenPttIds: [String] = []

    var onLocalImageLookup: ((String, String) -> Data?)?
    var onIncomingRelaySession: ((String, [String: Any], Data?) -> Bool)?
    var onIncomingPttVoice: ((PttMessage) -> Void)?
    var onStateChanged: (([BlePeerInfo], String) -> Void)?

    private(set) var statusText: String = "Đang tắt BLE"

    init(stationId: String, apiKey: String) {
        self.myStationId = stationId.uppercased()
        let digest = SHA256.hash(data: Data(apiKey.utf8))
        self.authSecret = digest.map { String(format: "%02x", $0) }.prefix(16).joined()
        super.init()
    }

    func updateIdentity(stationId: String, apiKey: String) {
        lock.lock()
        myStationId = stationId.uppercased()
        let digest = SHA256.hash(data: Data(apiKey.utf8))
        authSecret = digest.map { String(format: "%02x", $0) }.prefix(16).joined()
        lock.unlock()
    }

    func updateBeaconState(uplinkScore: Int, pendingCount: Int, isHostRole: Bool, lanGroupId: Int = 0) {
        lock.lock()
        myUplinkScore = max(0, min(2, uplinkScore))
        myPendingCount = max(0, min(255, pendingCount))
        myIsHostRole = isHostRole
        myLanGroupId = lanGroupId & 0xFF
        let running = isRunning
        lock.unlock()
        guard running else { return }
        queue.async { [weak self] in
            self?.refreshBeaconCharacteristic()
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            if self.isRunning {
                self.lock.unlock()
                return
            }
            self.isRunning = true
            self.statusText = "Đang khởi động BLE Mesh..."
            self.lock.unlock()
            if self.central == nil {
                self.central = CBCentralManager(delegate: self, queue: self.queue)
            }
            if self.peripheralMgr == nil {
                self.peripheralMgr = CBPeripheralManager(delegate: self, queue: self.queue)
            }
            self.notifyState()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            self.isRunning = false
            self.peerMap.removeAll()
            self.discoveredPeripherals.removeAll()
            self.statusText = "Đã tắt BLE Mesh"
            self.lock.unlock()
            self.central?.stopScan()
            self.peripheralMgr?.stopAdvertising()
            self.notifyState()
        }
    }

    func getPeers() -> [BlePeerInfo] {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        lock.lock()
        peerMap = peerMap.filter { now - $0.value.lastSeenMs <= Self.peerTtlMs }
        let out = peerMap.values.sorted {
            if $0.uplinkScore != $1.uplinkScore { return $0.uplinkScore > $1.uplinkScore }
            return $0.rssi > $1.rssi
        }
        lock.unlock()
        return out
    }

    private func notifyState() {
        let list = getPeers()
        let txt = statusText
        DispatchQueue.main.async { [weak self] in
            self?.onStateChanged?(list, txt)
        }
    }

    // MARK: - Exact APK 15-byte Beacon
    private func buildBeaconBytes() -> Data {
        lock.lock()
        let up = myUplinkScore
        let pend = myPendingCount
        let isHost = myIsHostRole
        let sid = myStationId
        let lanGrp = myLanGroupId
        lock.unlock()

        var out = Data(count: 15)
        out[0] = Self.magicByte
        out[1] = Self.protoVer
        out[2] = UInt8((up & 0x0F) | (isHost ? 0x80 : 0x00))
        out[3] = UInt8(pend & 0xFF)
        out[4] = 0x00
        out[5] = 0x00
        let idBytes = Array(sid.utf8)
        for i in 0..<8 {
            out[6 + i] = i < idBytes.count ? idBytes[i] : 0x20
        }
        out[14] = UInt8(lanGrp & 0xFF)
        return out
    }

    private func parseBeaconBytes(_ data: Data, rssi: Int) -> BlePeerInfo? {
        guard data.count >= 14 else { return nil }
        let bytes = [UInt8](data)
        guard bytes[0] == Self.magicByte, (bytes[1] == 0x01 || bytes[1] == 0x02) else { return nil }
        let flags = Int(bytes[2])
        let uplink = flags & 0x0F
        let isHost = (flags & 0x80) != 0
        let pending = Int(bytes[3])
        let psm = (Int(bytes[4]) << 8) | Int(bytes[5])
        let sidBytes = bytes[6..<14]
        let sid = String(bytes: sidBytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        guard !sid.isEmpty, sid != String(myStationId.prefix(8)) else { return nil }
        let lanGrp = bytes.count >= 15 ? Int(bytes[14]) : 0
        return BlePeerInfo(
            stationId: sid,
            uplinkScore: uplink,
            pendingCount: pending,
            rssi: rssi,
            lastSeenMs: Int64(Date().timeIntervalSince1970 * 1000),
            psm: psm,
            isHostRole: isHost,
            lanGroupId: lanGrp
        )
    }

    // MARK: - Exact APK Framed Packet Codec
    private static func uint32BE(_ v: UInt32) -> Data {
        var be = v.bigEndian
        return Data(bytes: &be, count: 4)
    }

    private static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        guard data.count >= offset + 4 else { return 0 }
        let b0 = UInt32(data[data.startIndex + offset]) << 24
        let b1 = UInt32(data[data.startIndex + offset + 1]) << 16
        let b2 = UInt32(data[data.startIndex + offset + 2]) << 8
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return b0 | b1 | b2 | b3
    }

    private static func packFrame(header: [String: Any], payload: Data? = nil) -> Data {
        let hData = (try? JSONSerialization.data(withJSONObject: header)) ?? Data("{}".utf8)
        var inner = Data()
        inner.append(uint32BE(UInt32(hData.count)))
        inner.append(hData)
        if let p = payload, !p.isEmpty {
            inner.append(p)
        }
        var framed = Data()
        framed.append(uint32BE(UInt32(inner.count)))
        framed.append(inner)
        return framed
    }

    private static func tryUnpackFrame(_ buffer: inout Data) -> ([String: Any], Data?)? {
        guard buffer.count >= 8 else { return nil }
        let totalLen = Int(readUInt32BE(buffer, offset: 0))
        guard totalLen >= 4 && totalLen <= 1_200_000 else {
            buffer.removeAll()
            return nil
        }
        guard buffer.count >= 4 + totalLen else { return nil }
        let inner = buffer.subdata(in: 4..<(4 + totalLen))
        buffer.removeSubrange(0..<(4 + totalLen))

        let hLen = Int(readUInt32BE(inner, offset: 0))
        guard hLen >= 2 && 4 + hLen <= inner.count else { return nil }
        let hData = inner.subdata(in: 4..<(4 + hLen))
        guard let header = try? JSONSerialization.jsonObject(with: hData) as? [String: Any] else { return nil }
        let bin = (4 + hLen < inner.count) ? inner.subdata(in: (4 + hLen)..<inner.count) : nil
        return (header, bin)
    }

    // MARK: - Outbound Operations
    func requestImageFromPeer(relPath: String, ticketCode: String, timeoutSec: TimeInterval = 4.0) -> Data? {
        let peersNow = getPeers()
        guard !peersNow.isEmpty else { return nil }
        guard let (pid, peripheral) = findPeripheral(for: peersNow.first!.stationId) else { return nil }
        let sem = DispatchSemaphore(value: 0)
        var outImg: Data?
        queue.async { [weak self] in
            guard let self = self else { sem.signal(); return }
            let hdr: [String: Any] = [
                "op": "REQ_IMG",
                "secret": self.authSecret,
                "rel_path": relPath,
                "ticket_code": ticketCode
            ]
            self.pendingImageCallbacks[pid] = { data in
                outImg = data
                sem.signal()
            }
            self.pendingWrites[pid] = Self.packFrame(header: hdr)
            self.central?.connect(peripheral, options: nil)
        }
        _ = sem.wait(timeout: .now() + timeoutSec)
        queue.async { [weak self] in
            self?.pendingImageCallbacks.removeValue(forKey: pid)
            self?.pendingWrites.removeValue(forKey: pid)
        }
        return outImg
    }

    func sendPttToPeers(_ msg: PttMessage) {
        let peersNow = getPeers()
        guard !peersNow.isEmpty else { return }
        let hdr: [String: Any] = [
            "op": "PTT_VOICE",
            "secret": authSecret,
            "msg_id": msg.msgId,
            "sender_id": msg.senderId,
            "sender_name": msg.senderName,
            "target_id": msg.targetId,
            "duration_ms": msg.durationMs,
            "hop": 1
        ]
        let frame = Self.packFrame(header: hdr, payload: msg.adpcmBytes)
        queue.async { [weak self] in
            guard let self = self else { return }
            for p in peersNow.prefix(3) {
                if let (pid, per) = self.findPeripheral(for: p.stationId) {
                    self.pendingWrites[pid] = frame
                    self.central?.connect(per, options: nil)
                }
            }
        }
    }

    private func findPeripheral(for stationId: String) -> (UUID, CBPeripheral)? {
        lock.lock()
        defer { lock.unlock() }
        for (pid, sid) in peripheralToStation where sid == stationId {
            if let per = discoveredPeripherals[pid] {
                return (pid, per)
            }
        }
        return nil
    }

    // MARK: - CBCentralManagerDelegate
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            statusText = "BLE Mesh đang hoạt động"
            central.scanForPeripherals(withServices: [Self.advServiceUUID, Self.gattServiceUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        case .poweredOff:
            statusText = "Chưa bật Bluetooth trên iPhone"
        case .unauthorized:
            statusText = "Chưa cấp quyền Bluetooth"
        default:
            statusText = "BLE đang chờ sẵn sàng..."
        }
        notifyState()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let pid = peripheral.identifier
        lock.lock()
        discoveredPeripherals[pid] = peripheral
        lock.unlock()

        if let sdDict = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
           let raw = sdDict[Self.advServiceUUID],
           let peer = parseBeaconBytes(raw, rssi: RSSI.intValue) {
            lock.lock()
            peerMap[peer.stationId] = peer
            peripheralToStation[pid] = peer.stationId
            lock.unlock()
            notifyState()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.delegate = self
        peripheral.discoverServices([Self.gattServiceUUID, Self.advServiceUUID])
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services else { return }
        for s in services {
            peripheral.discoverCharacteristics([Self.gattTxUUID, Self.gattRxUUID, Self.gattBeaconUUID], for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let chars = service.characteristics else { return }
        let pid = peripheral.identifier
        for ch in chars {
            if ch.uuid == Self.gattBeaconUUID {
                peripheral.readValue(for: ch)
            } else if ch.uuid == Self.gattRxUUID {
                peripheral.setNotifyValue(true, for: ch)
            } else if ch.uuid == Self.gattTxUUID, let frame = pendingWrites.removeValue(forKey: pid) {
                writeChunked(frame, to: ch, on: peripheral)
            }
        }
    }

    private func writeChunked(_ data: Data, to char: CBCharacteristic, on peripheral: CBPeripheral) {
        let maxLen = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
        var offset = 0
        while offset < data.count {
            let end = min(data.count, offset + maxLen)
            let chunk = data.subdata(in: offset..<end)
            let writeType: CBCharacteristicWriteType = char.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
            peripheral.writeValue(chunk, for: char, type: writeType)
            offset = end
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        let pid = peripheral.identifier
        if characteristic.uuid == Self.gattBeaconUUID {
            if let peer = parseBeaconBytes(data, rssi: -60) {
                lock.lock()
                peerMap[peer.stationId] = peer
                peripheralToStation[pid] = peer.stationId
                lock.unlock()
                notifyState()
            }
            return
        }
        if characteristic.uuid == Self.gattRxUUID {
            var buf = rxBuffers[pid] ?? Data()
            buf.append(data)
            if let (hdr, bin) = Self.tryUnpackFrame(&buf) {
                if let cb = pendingImageCallbacks.removeValue(forKey: pid) {
                    let ok = (hdr["ok"] as? Bool) == true
                    cb(ok ? bin : nil)
                }
            }
            rxBuffers[pid] = buf
        }
    }

    // MARK: - CBPeripheralManagerDelegate (GATT Server + Advertising)
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn, isRunning else { return }
        if !gattServiceAdded {
            let tx = CBMutableCharacteristic(type: Self.gattTxUUID, properties: [.write, .writeWithoutResponse], value: nil, permissions: [.writeable])
            let rx = CBMutableCharacteristic(type: Self.gattRxUUID, properties: [.notify], value: nil, permissions: [.readable])
            let bc = CBMutableCharacteristic(type: Self.gattBeaconUUID, properties: [.read], value: nil, permissions: [.readable])
            let svc = CBMutableService(type: Self.gattServiceUUID, primary: true)
            svc.characteristics = [tx, rx, bc]
            txChar = tx
            rxChar = rx
            beaconChar = bc
            peripheral.add(svc)
            gattServiceAdded = true
        }
        startAdvertising()
    }

    private func startAdvertising() {
        guard let pm = peripheralMgr, pm.state == .poweredOn else { return }
        pm.stopAdvertising()
        pm.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.advServiceUUID, Self.gattServiceUUID],
            CBAdvertisementDataLocalNameKey: String(myStationId.prefix(8))
        ])
    }

    private func refreshBeaconCharacteristic() {
        guard let bc = beaconChar else { return }
        bc.value = buildBeaconBytes()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        if request.characteristic.uuid == Self.gattBeaconUUID {
            request.value = buildBeaconBytes()
            peripheral.respond(to: request, withResult: .success)
            return
        }
        peripheral.respond(to: request, withResult: .attributeNotFound)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for req in requests {
            if req.characteristic.uuid == Self.gattTxUUID, let chunk = req.value {
                let cid = req.central.identifier
                var buf = serverRxBuffers[cid] ?? Data()
                buf.append(chunk)
                while let (hdr, bin) = Self.tryUnpackFrame(&buf) {
                    handleIncomingRequest(hdr: hdr, bin: bin, central: req.central)
                }
                serverRxBuffers[cid] = buf
            }
            peripheral.respond(to: req, withResult: .success)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        if !subscribedCentrals.contains(where: { $0.identifier == central.identifier }) {
            subscribedCentrals.append(central)
        }
    }

    private func handleIncomingRequest(hdr: [String: Any], bin: Data?, central: CBCentral) {
        let op = "\(hdr["op"] ?? "")"
        switch op {
        case "REQ_IMG":
            let rel = "\(hdr["rel_path"] ?? "")"
            let tc = "\(hdr["ticket_code"] ?? "")"
            let img = onLocalImageLookup?(rel, tc)
            let respHdr: [String: Any] = ["ok": (img != nil && !(img?.isEmpty ?? true)), "bin_size": img?.count ?? 0]
            sendNotify(Self.packFrame(header: respHdr, payload: img), to: central)
        case "RELAY_SESSION":
            let act = "\(hdr["action"] ?? "IN")"
            let sess = (hdr["session"] as? [String: Any]) ?? [:]
            let ok = onIncomingRelaySession?(act, sess, bin) ?? false
            sendNotify(Self.packFrame(header: ["ok": ok]), to: central)
        case "PTT_VOICE":
            let msgId = "\(hdr["msg_id"] ?? "")"
            if !msgId.isEmpty && !seenPttIds.contains(msgId), let audio = bin, !audio.isEmpty {
                seenPttIds.append(msgId)
                if seenPttIds.count > 120 { seenPttIds.removeFirst() }
                let msg = PttMessage(
                    msgId: msgId,
                    senderId: "\(hdr["sender_id"] ?? "BLE")",
                    senderName: "\(hdr["sender_name"] ?? "BLE")",
                    targetId: "\(hdr["target_id"] ?? "ALL")",
                    durationMs: (hdr["duration_ms"] as? NSNumber)?.intValue ?? 0,
                    adpcmBytes: audio,
                    viaTier: "BLE"
                )
                DispatchQueue.main.async { [weak self] in
                    self?.onIncomingPttVoice?(msg)
                }
            }
        default:
            break
        }
    }

    private func sendNotify(_ data: Data, to central: CBCentral) {
        guard let rx = rxChar, let pm = peripheralMgr else { return }
        let chunkLen = max(20, central.maximumUpdateValueLength)
        var offset = 0
        while offset < data.count {
            let end = min(data.count, offset + chunkLen)
            let sub = data.subdata(in: offset..<end)
            _ = pm.updateValue(sub, for: rx, onSubscribedCentrals: [central])
            offset = end
        }
    }
}
