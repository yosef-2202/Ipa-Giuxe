import Foundation
import UIKit

final class ImageStore {
    let rootDir: URL
    let activeDir: URL
    let historyDir: URL
    private let memCache = NSCache<NSString, NSData>()
    private let fm = FileManager.default

    init() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.rootDir = docs.appendingPathComponent("SmartParkingData", isDirectory: true)
        self.activeDir = rootDir.appendingPathComponent("active", isDirectory: true)
        self.historyDir = rootDir.appendingPathComponent("history", isDirectory: true)
        memCache.totalCostLimit = 24 * 1024 * 1024
        ensureDirs()
    }

    func ensureDirs() {
        try? fm.createDirectory(at: activeDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: historyDir, withIntermediateDirectories: true)
    }

    static func validateImageTicketMatch(filename: String, ticketCode: String) -> Bool {
        let cleanTc = ticketCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let base = URL(fileURLWithPath: filename).lastPathComponent.uppercased()
        if cleanTc.isEmpty || base.isEmpty { return false }
        if filename.contains("..") { return false }
        return base.contains(cleanTc)
    }

    func localURL(for relPath: String) -> URL? {
        let clean = relPath.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if clean.isEmpty || clean.contains("..") { return nil }
        return rootDir.appendingPathComponent(clean)
    }

    func processAndStamp(
        image: UIImage,
        qualityMode: String,
        ticketCode: String,
        plate: String,
        operatorName: String,
        gps: String,
        direction: String,
        stationId: String,
        zoomFactor: Double = 1.0
    ) -> Data {
        let maxW: CGFloat = qualityMode == "hd" ? 760 : 560
        let jpegQ: CGFloat = qualityMode == "hd" ? 0.78 : 0.68

        // Normalize orientation & apply digital zoom crop if user set >1.0x
        var working = normalizedImage(image)
        if zoomFactor > 1.05 {
            working = centerCrop(working, factor: CGFloat(min(3.0, zoomFactor)))
        }

        let origSize = working.size
        let scale = origSize.width > maxW ? (maxW / origSize.width) : 1.0
        let targetSize = CGSize(
            width: max(1, round(origSize.width * scale)),
            height: max(1, round(origSize.height * scale))
        )

        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let stamped = renderer.image { ctx in
            working.draw(in: CGRect(origin: .zero, size: targetSize))

            // Draw compact translucent dark bar at bottom with metadata watermark
            let line1Parts = [direction.uppercased(), ticketCode.uppercased(), plate.uppercased()]
                .filter { !$0.isEmpty }
            let line1 = line1Parts.joined(separator: " • ")
            var line2Parts = [VnTime.nowDateTimeStr(), stationId]
            if !operatorName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                line2Parts.append(operatorName.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if !gps.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                line2Parts.append("GPS:\(gps)")
            }
            let line2 = line2Parts.joined(separator: " | ")

            let barH: CGFloat = max(36, targetSize.height * 0.085)
            let barRect = CGRect(x: 0, y: targetSize.height - barH, width: targetSize.width, height: barH)
            UIColor.black.withAlphaComponent(0.62).setFill()
            ctx.fill(barRect)

            let font1 = UIFont.boldSystemFont(ofSize: max(11, min(16, targetSize.width * 0.028)))
            let font2 = UIFont.systemFont(ofSize: max(9, min(12, targetSize.width * 0.021)), weight: .medium)
            let attrs1: [NSAttributedString.Key: Any] = [.font: font1, .foregroundColor: UIColor.white]
            let attrs2: [NSAttributedString.Key: Any] = [.font: font2, .foregroundColor: UIColor(white: 0.9, alpha: 1)]

            let padX: CGFloat = 8
            (line1 as NSString).draw(at: CGPoint(x: padX, y: barRect.minY + 4), withAttributes: attrs1)
            (line2 as NSString).draw(at: CGPoint(x: padX, y: barRect.minY + barH * 0.52), withAttributes: attrs2)
        }
        return stamped.jpegData(compressionQuality: jpegQ) ?? Data()
    }

    private func normalizedImage(_ img: UIImage) -> UIImage {
        if img.imageOrientation == .up { return img }
        let renderer = UIGraphicsImageRenderer(size: img.size)
        return renderer.image { _ in
            img.draw(in: CGRect(origin: .zero, size: img.size))
        }
    }

    private func centerCrop(_ img: UIImage, factor: CGFloat) -> UIImage {
        guard let cg = img.cgImage else { return img }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        let cw = max(1, w / factor)
        let ch = max(1, h / factor)
        let rect = CGRect(x: (w - cw) / 2.0, y: (h - ch) / 2.0, width: cw, height: ch).integral
        guard let cropped = cg.cropping(to: rect) else { return img }
        return UIImage(cgImage: cropped, scale: img.scale, orientation: .up)
    }

    func saveActiveImage(ticketCode: String, data: Data) -> String {
        let tc = ticketCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let rel = "active/\(tc).jpg"
        guard !data.isEmpty, let url = localURL(for: rel) else { return rel }
        ensureDirs()
        try? data.write(to: url, options: [.atomic])
        memCache.setObject(data as NSData, forKey: rel as NSString, cost: data.count)
        return rel
    }

    func saveHistoryImage(logDate: String, filename: String, data: Data) -> String {
        let dateDir = logDate.isEmpty ? VnTime.todayStr() : logDate
        let rel = "history/\(dateDir)/\(filename)"
        guard !data.isEmpty, let url = localURL(for: rel) else { return rel }
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic])
        memCache.setObject(data as NSData, forKey: rel as NSString, cost: data.count)
        return rel
    }

    func cacheDownloadedImage(relPath: String, data: Data) {
        guard !data.isEmpty else { return }
        memCache.setObject(data as NSData, forKey: relPath as NSString, cost: data.count)
        let norm = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        guard norm.hasPrefix("active/"), let url = localURL(for: relPath) else { return }
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic])
    }

    func loadLocalBytes(_ relPath: String) -> Data? {
        if relPath.isEmpty { return nil }
        if let cached = memCache.object(forKey: relPath as NSString) {
            return cached as Data
        }
        guard let url = localURL(for: relPath), fm.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        memCache.setObject(data as NSData, forKey: relPath as NSString, cost: data.count)
        return data
    }

    func removeActiveLeftover(ticketCode: String) {
        let tc = ticketCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let rel = "active/\(tc).jpg"
        memCache.removeObject(forKey: rel as NSString)
        if let url = localURL(for: rel) {
            try? fm.removeItem(at: url)
        }
    }

    func computeStats(db: ParkingDatabase) -> StorageStats {
        let protected = db.getProtectedImagePaths()
        var syncedBytes: Int64 = 0
        var syncedFiles = 0
        var activeBytes: Int64 = 0
        var activeFiles = 0

        if let e = fm.enumerator(at: rootDir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let fileURL as URL in e {
                guard let rv = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      rv.isRegularFile == true else { continue }
                let rel = fileURL.path.replacingOccurrences(of: rootDir.path + "/", with: "")
                let ext = fileURL.pathExtension.lowercased()
                guard ext == "jpg" || ext == "jpeg" || ext == "png" else { continue }
                let sz = Int64(rv.fileSize ?? 0)
                if rel.hasPrefix("history/") && !protected.contains(rel) {
                    syncedBytes += sz
                    syncedFiles += 1
                } else {
                    activeBytes += sz
                    activeFiles += 1
                }
            }
        }

        let dbSt = db.getStats()
        var freeMb = 0.0
        var totalMb = 0.0
        if let attrs = try? fm.attributesOfFileSystem(forPath: rootDir.path) {
            if let f = attrs[.systemFreeSize] as? NSNumber { freeMb = f.doubleValue / (1024.0 * 1024.0) }
            if let t = attrs[.systemSize] as? NSNumber { totalMb = t.doubleValue / (1024.0 * 1024.0) }
        }

        return StorageStats(
            rootPath: "Documents/SmartParkingData",
            syncedHistoryBytes: syncedBytes,
            syncedHistoryFiles: syncedFiles,
            activeAndPendingBytes: activeBytes,
            activeAndPendingFiles: activeFiles,
            databaseBytes: dbSt.dbBytes,
            totalBytes: syncedBytes + activeBytes + dbSt.dbBytes,
            totalSessionsInDb: dbSt.total,
            syncedOutSessionsInDb: dbSt.syncedOut,
            unsyncedSessionsCount: dbSt.unsyncedSessions,
            unsyncedAuditCount: dbSt.unsyncedAudit,
            unsyncedUnlockCount: dbSt.unsyncedUnlock,
            diskFreeMb: freeMb,
            diskTotalMb: totalMb
        )
    }

    func cleanSyncedHistoryImages(db: ParkingDatabase, olderThanDays: Int = 0) -> (Int, Int64) {
        let protected = db.getProtectedImagePaths()
        let cutoff = olderThanDays > 0 ? VnTime.daysAgoDateStr(olderThanDays) : ""
        var count = 0
        var freed: Int64 = 0

        if let e = fm.enumerator(at: historyDir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let fileURL as URL in e {
                guard let rv = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      rv.isRegularFile == true else { continue }
                let rel = fileURL.path.replacingOccurrences(of: rootDir.path + "/", with: "")
                if protected.contains(rel) { continue }
                if !cutoff.isEmpty {
                    let parts = rel.split(separator: "/")
                    if parts.count >= 2, String(parts[1]) >= cutoff { continue }
                }
                let sz = Int64(rv.fileSize ?? 0)
                if (try? fm.removeItem(at: fileURL)) != nil {
                    memCache.removeObject(forKey: rel as NSString)
                    count += 1
                    freed += sz
                }
            }
        }
        return (count, freed)
    }

    func wipeAllImages() {
        memCache.removeAllObjects()
        try? fm.removeItem(at: activeDir)
        try? fm.removeItem(at: historyDir)
        ensureDirs()
    }
}
