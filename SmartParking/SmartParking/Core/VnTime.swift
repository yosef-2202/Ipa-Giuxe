import Foundation

enum VnTime {
    static let timeZone = TimeZone(secondsFromGMT: 7 * 3600)!

    private static func makeFormatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = pattern
        return f
    }

    static var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    static func nowDate() -> Date { Date() }

    static func nowDateTimeStr() -> String {
        makeFormatter("yyyy-MM-dd HH:mm:ss").string(from: nowDate())
    }

    static func todayStr() -> String {
        makeFormatter("yyyy-MM-dd").string(from: nowDate())
    }

    static func nowTimeShort() -> String {
        makeFormatter("HH:mm:ss").string(from: nowDate())
    }

    static func nowCompactId() -> String {
        makeFormatter("yyMMddHHmmss").string(from: nowDate())
    }

    static func formatDateTime(_ date: Date) -> String {
        makeFormatter("yyyy-MM-dd HH:mm:ss").string(from: date)
    }

    static func formatDate(_ date: Date) -> String {
        makeFormatter("yyyy-MM-dd").string(from: date)
    }

    static func formatTimeShort(_ date: Date) -> String {
        makeFormatter("HH:mm:ss").string(from: date)
    }

    static func daysAgoDateStr(_ days: Int) -> String {
        let d = calendar.date(byAdding: .day, value: -days, to: nowDate()) ?? nowDate()
        return formatDate(d)
    }

    static func parseDateTime(_ raw: String?) -> Date? {
        guard let raw = raw else { return nil }
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "T", with: " ")
        if let dotIdx = s.firstIndex(of: ".") {
            s = String(s[..<dotIdx])
        }
        if s.isEmpty { return nil }
        for pattern in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            let f = makeFormatter(pattern)
            if let d = f.date(from: s) {
                return d
            }
        }
        return nil
    }

    static func parseToMillis(_ raw: String?) -> Int64 {
        guard let d = parseDateTime(raw) else { return 0 }
        return Int64(d.timeIntervalSince1970 * 1000.0)
    }

    static func formatVnd(_ amount: Int) -> String {
        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        fmt.groupingSeparator = "."
        fmt.decimalSeparator = ","
        let num = fmt.string(from: NSNumber(value: amount)) ?? "\(amount)"
        return "\(num) đ"
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024.0
        if mb < 1024.0 { return String(format: "%.2f MB", mb) }
        return String(format: "%.2f GB", mb / 1024.0)
    }
}
