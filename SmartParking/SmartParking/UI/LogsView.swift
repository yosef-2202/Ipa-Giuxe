import SwiftUI
import UIKit

struct LogsView: View {
    @EnvironmentObject var vm: ParkingViewModel
    @State private var filterLevel: String = "ALL"
    @State private var searchText: String = ""

    private var dark: Bool { vm.config.darkTheme }

    private var filtered: [AppLogEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return vm.logEntries.reversed().filter { it in
            if filterLevel != "ALL" && it.level.rawValue != filterLevel { return false }
            if !q.isEmpty && !it.text.lowercased().contains(q) && !it.ts.contains(q) { return false }
            return true
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                SurfaceCard(dark: dark) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("🧾 Nhật ký & Lỗi (Log trực tiếp)")
                                .font(.system(size: 15, weight: .heavy))
                                .foregroundColor(AppTheme.text(dark))
                            Text("Tự động xóa sau 15 phút • Lưu RAM tối đa 300 dòng")
                                .font(.system(size: 11.5))
                                .foregroundColor(AppTheme.muted(dark))
                        }
                        Spacer()
                        SoftBadge(text: "\(vm.logErrorCount) lỗi", color: vm.logErrorCount > 0 ? AppTheme.err : AppTheme.ok)
                    }

                    HStack(spacing: 6) {
                        levelChip("Tất cả", "ALL")
                        levelChip("Chỉ lỗi", "ERR")
                        levelChip("Cảnh báo", "WARN")
                        levelChip("OK", "OK")
                    }

                    HStack(spacing: 8) {
                        TextField("Lọc SQL, FTP, mã thẻ...", text: $searchText)
                            .padding(.horizontal, 10)
                            .frame(height: 38)
                            .background(AppTheme.sub(dark))
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                        Button("📋 Chép") {
                            let txt = filtered.map { "[\($0.ts)] [\($0.level.rawValue)] \($0.text)" }.joined(separator: "\n")
                            UIPasteboard.general.string = txt
                            vm.toast("Đã chép \(filtered.count) dòng log!", kind: "ok")
                        }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(AppTheme.text(dark))
                        .padding(.horizontal, 10)
                        .frame(height: 38)
                        .background(AppTheme.sub(dark))
                        .clipShape(RoundedRectangle(cornerRadius: 9))

                        Button("🗑️") {
                            vm.clearLogs()
                        }
                        .font(.system(size: 13))
                        .frame(width: 38, height: 38)
                        .background(AppTheme.err.opacity(0.18))
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        if filtered.isEmpty {
                            Text("Chưa có dòng log nào.")
                                .font(.system(size: 12.5))
                                .foregroundColor(AppTheme.muted(dark))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 24)
                        } else {
                            ForEach(filtered) { item in
                                HStack(alignment: .top, spacing: 6) {
                                    Text("[\(item.ts)]")
                                        .foregroundColor(Color.gray)
                                    Text("[\(item.level.rawValue)]")
                                        .bold()
                                        .foregroundColor(colorFor(item.level))
                                    Text(item.text)
                                        .foregroundColor(.white.opacity(0.92))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .font(.system(size: 11, design: .monospaced))
                                .padding(6)
                                .background(colorFor(item.level).opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                    .padding(8)
                    .background(Color(red: 2/255, green: 6/255, blue: 23/255))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 118)
        }
        .onAppear { vm.refreshLogsFromBuffer() }
    }

    private func levelChip(_ label: String, _ value: String) -> some View {
        let active = filterLevel == value
        return Button {
            filterLevel = value
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: active ? .bold : .semibold))
                .foregroundColor(active ? AppTheme.shopeeLight : AppTheme.muted(dark))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(active ? AppTheme.shopee.opacity(0.16) : AppTheme.sub(dark))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func colorFor(_ level: AppLogLevel) -> Color {
        switch level {
        case .err: return AppTheme.err
        case .warn: return AppTheme.warn
        case .ok: return AppTheme.ok
        case .info: return AppTheme.priLight
        }
    }
}
