import Foundation

final class TicketValidator {
    private let lock = NSLock()
    private var whitelist: Set<String> = []
    private var loadedFromSource = false
    private let fileURL: URL
    var ticketPrefix: String

    init(storageDir: URL, ticketPrefix: String = "BGXGL") {
        self.fileURL = storageDir.appendingPathComponent("whitelist.json")
        self.ticketPrefix = ticketPrefix
        loadFromDisk()
    }

    func loadFromDisk() {
        lock.lock()
        defer { lock.unlock() }
        whitelist.removeAll()
        loadedFromSource = false
        guard let data = try? Data(contentsOf: fileURL),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return
        }
        for raw in arr {
            let v = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if !v.isEmpty { whitelist.insert(v) }
        }
        loadedFromSource = true
    }

    private func persistUnlocked() {
        let sorted = whitelist.sorted()
        guard let data = try? JSONSerialization.data(withJSONObject: sorted, options: [.prettyPrinted]) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    @discardableResult
    func updateActiveTickets(_ activeList: [String]) -> Bool {
        let cleaned = Set(activeList.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }.filter { !$0.isEmpty })
        lock.lock()
        defer { lock.unlock() }
        if cleaned != whitelist || !loadedFromSource {
            whitelist = cleaned
            loadedFromSource = true
            persistUnlocked()
            return true
        }
        return false
    }

    func removeTicketsLocal(_ codes: [String]) {
        guard !codes.isEmpty else { return }
        let rem = Set(codes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() })
        lock.lock()
        let before = whitelist.count
        whitelist.subtract(rem)
        if whitelist.count != before {
            persistUnlocked()
        }
        lock.unlock()
    }

    func clearAllLocal() {
        lock.lock()
        whitelist.removeAll()
        loadedFromSource = false
        try? FileManager.default.removeItem(at: fileURL)
        lock.unlock()
    }

    func getActiveCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return whitelist.count
    }

    func isLoaded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return loadedFromSource
    }

    func getSortedList() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return whitelist.sorted()
    }

    func normalize(_ rawCode: String?) -> String {
        let prefix = ticketPrefix.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let pfx = prefix.isEmpty ? "BGXGL" : prefix
        let s = (rawCode ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.isEmpty { return "" }

        if (1...4).contains(s.count), s.allSatisfy({ $0.isNumber }) {
            let padded = String(repeating: "0", count: max(0, 4 - s.count)) + s
            let chk = Self.calcLuhnCheckDigit("\(pfx)\(padded)")
            return "\(pfx)-\(padded)-\(chk)"
        }

        let parts = s.split(separator: "-")
        if parts.count == 2, String(parts[0]) == pfx, (1...4).contains(parts[1].count), parts[1].allSatisfy({ $0.isNumber }) {
            let num = String(parts[1])
            let padded = String(repeating: "0", count: max(0, 4 - num.count)) + num
            let chk = Self.calcLuhnCheckDigit("\(pfx)\(padded)")
            return "\(pfx)-\(padded)-\(chk)"
        }

        return s
    }

    func validate(_ rawCode: String?) -> (Bool, String) {
        let prefix = ticketPrefix.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let pfx = prefix.isEmpty ? "BGXGL" : prefix
        let code = normalize(rawCode)
        let parts = code.split(separator: "-").map { String($0) }
        guard parts.count == 3,
              parts[0] == pfx,
              parts[1].count == 4,
              parts[2].count == 1 else {
            return (false, "Sai định dạng thẻ (Chuẩn: \(pfx)-XXXX-C hoặc nhập 4 số giữa)")
        }
        guard parts[1].allSatisfy({ $0.isNumber }), parts[2].allSatisfy({ $0.isNumber }) else {
            return (false, "Mã thẻ chứa ký tự không hợp lệ")
        }
        if parts[2] != Self.calcLuhnCheckDigit("\(parts[0])\(parts[1])") {
            return (false, "Sai số kiểm tra (Check Digit)!")
        }

        lock.lock()
        let loaded = loadedFromSource
        let exists = whitelist.contains(code)
        lock.unlock()

        if !loaded {
            return (false, "Chưa tải được danh sách thẻ phát hành từ MySQL/SV! Vui lòng đồng bộ.")
        }
        if !exists {
            return (false, "Thẻ \(code) CHƯA PHÁT HÀNH hoặc ĐÃ BÁO MẤT VĨNH VIỄN!")
        }
        return (true, code)
    }

    static func calcLuhnCheckDigit(_ codeStr: String) -> String {
        var digits: [Int] = []
        for scalar in codeStr.uppercased().unicodeScalars {
            let v = Int(scalar.value)
            if v >= 48 && v <= 57 {
                digits.append(v - 48)
            } else if v >= 65 && v <= 90 {
                digits.append(v - 55)
            }
        }
        var total = 0
        for (idx, d) in digits.reversed().enumerated() {
            if idx % 2 == 0 {
                let doubled = d * 2
                total += (doubled / 10) + (doubled % 10)
            } else {
                total += d
            }
        }
        return String((10 - (total % 10)) % 10)
    }
}
