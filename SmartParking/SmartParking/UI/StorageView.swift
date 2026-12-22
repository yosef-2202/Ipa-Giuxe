import SwiftUI

struct StorageView: View {
    @EnvironmentObject var vm: ParkingViewModel
    @State private var svUrlInput: String = ""
    @State private var zoomVal: Double = 1.0
    @State private var showWipeConfirm: Bool = false

    private var dark: Bool { vm.config.darkTheme }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                cameraPrefsCard
                serverConfigCard
                storageUsageCard
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 118)
        }
        .onAppear {
            svUrlInput = vm.config.svRelayUrl
            zoomVal = vm.config.cameraZoom
            Task { await vm.refreshStorageStats() }
        }
    }

    private var cameraPrefsCard: some View {
        SurfaceCard(dark: dark) {
            Text("📷 Cấu hình Camera (Lưu theo người dùng)")
                .font(.system(size: 14.5, weight: .heavy))
                .foregroundColor(AppTheme.text(dark))

            HStack {
                Text("Khung ảnh mặc định")
                    .font(.system(size: 13))
                    .foregroundColor(AppTheme.muted(dark))
                Spacer()
                Button(vm.config.cameraOrientation == "landscape" ? "▭ Ngang 4:3" : "▯ Dọc 3:4") {
                    let next = vm.config.cameraOrientation == "landscape" ? "portrait" : "landscape"
                    vm.saveCameraPrefs(orientation: next)
                }
                .font(.system(size: 12.5, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(AppTheme.pri)
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Ống kính camera")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.muted(dark))
                Picker("Ống kính", selection: Binding(
                    get: { vm.config.cameraLens },
                    set: { vm.saveCameraPrefs(lens: $0) }
                )) {
                    Text("Tự động").tag("auto")
                    Text("0.5x Góc rộng").tag("ultrawide")
                    Text("1x Chính").tag("wide")
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Tiêu cự / Zoom mặc định")
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.muted(dark))
                    Spacer()
                    SoftBadge(text: String(format: "%.1fx", zoomVal), color: AppTheme.priLight)
                }
                Slider(value: $zoomVal, in: 0.5...3.0, step: 0.1) { editing in
                    if !editing {
                        vm.saveCameraPrefs(zoom: zoomVal)
                    }
                }
                .tint(AppTheme.shopee)
            }

            Toggle("🔔 Rung & âm thanh khi quét thẻ", isOn: Binding(
                get: { vm.config.scanFeedbackEnabled },
                set: { vm.saveCameraPrefs(feedback: $0) }
            ))
            .font(.system(size: 13, weight: .semibold))
            .tint(AppTheme.ok)
        }
    }

    private var serverConfigCard: some View {
        SurfaceCard(dark: dark) {
            Text("☁️ Máy chủ SV Relay & API")
                .font(.system(size: 14.5, weight: .heavy))
                .foregroundColor(AppTheme.text(dark))

            Toggle("Ưu tiên đẩy qua SV Relay (chống nghẽn API)", isOn: Binding(
                get: { vm.config.preferSvRelay },
                set: {
                    vm.config.preferSvRelay = $0
                    vm.saveConfig()
                }
            ))
            .font(.system(size: 12.5, weight: .semibold))
            .tint(AppTheme.ok)

            HStack(spacing: 8) {
                TextField("https://giuxe.onrender.com", text: $svUrlInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 13, design: .monospaced))
                    .padding(10)
                    .background(AppTheme.sub(dark))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                Button("Lưu") {
                    vm.config.svRelayUrl = svUrlInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    vm.saveConfig()
                    vm.toast("Đã lưu địa chỉ SV Relay!", kind: "ok")
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(AppTheme.pri)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            infoRow("Mã trạm iOS", vm.config.stationId)
            infoRow("Người trực", vm.config.deviceName.isEmpty ? "Chưa khai tên" : vm.config.deviceName)
            infoRow("Trạng thái SV/SQL", vm.apiState)
            infoRow("Độ trễ", vm.apiPingMs > 0 ? "\(vm.apiPingMs) ms" : "--")
        }
    }

    private var storageUsageCard: some View {
        SurfaceCard(dark: dark) {
            HStack {
                Text("💾 Bộ nhớ trên iPhone")
                    .font(.system(size: 14.5, weight: .heavy))
                    .foregroundColor(AppTheme.text(dark))
                Spacer()
                Button("🔄 Quét lại") {
                    Task { await vm.refreshStorageStats() }
                }
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(AppTheme.priLight)
            }

            HStack(spacing: 8) {
                MetricTile(dark: dark, label: "Ảnh đã đồng bộ", value: VnTime.formatBytes(vm.storageStats.syncedHistoryBytes), valueColor: AppTheme.ok)
                MetricTile(dark: dark, label: "Đang gửi/chờ", value: VnTime.formatBytes(vm.storageStats.activeAndPendingBytes), valueColor: AppTheme.warn)
            }
            HStack(spacing: 8) {
                MetricTile(dark: dark, label: "SQLite local", value: VnTime.formatBytes(vm.storageStats.databaseBytes), valueColor: AppTheme.priLight)
                MetricTile(dark: dark, label: "Trống trên máy", value: String(format: "%.0f MB", vm.storageStats.diskFreeMb))
            }

            Button {
                Task { await vm.cleanSyncedImages() }
            } label: {
                Text("🧹 Xóa ảnh đã đồng bộ (\(vm.storageStats.syncedHistoryFiles) file)")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(AppTheme.ok)
                    .clipShape(RoundedRectangle(cornerRadius: 11))
            }

            Button {
                Task { await vm.cleanOldDatabaseRows() }
            } label: {
                Text("🗜️ Dọn lượt cũ & nén SQLite")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(AppTheme.pri)
                    .clipShape(RoundedRectangle(cornerRadius: 11))
            }

            Button {
                Task { await vm.checkAppUpdateNow(silent: false) }
            } label: {
                Text("⬆️ Kiểm tra bản cập nhật hệ thống")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(AppTheme.pur)
                    .clipShape(RoundedRectangle(cornerRadius: 11))
            }

            if let upd = vm.latestUpdate, !upd.version.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Phiên bản mới nhất: v\(upd.version)")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(AppTheme.priLight)
                    if !upd.releaseNotes.isEmpty {
                        Text(upd.releaseNotes)
                            .font(.system(size: 11.5))
                            .foregroundColor(AppTheme.muted(dark))
                    }
                    if let url = URL(string: upd.downloadUrl), !upd.downloadUrl.isEmpty {
                        Link("Mở link tải cập nhật", destination: url)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(AppTheme.ok)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.sub(dark))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            Button {
                showWipeConfirm = true
            } label: {
                Text("🗑️ Xóa sạch dữ liệu cục bộ trên iPhone")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(AppTheme.err)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .overlay(RoundedRectangle(cornerRadius: 11).stroke(AppTheme.err.opacity(0.6), lineWidth: 1))
            }
            .alert("Xóa sạch bộ nhớ cục bộ?", isPresented: $showWipeConfirm) {
                Button("Hủy", role: .cancel) {}
                Button("Xóa sạch", role: .destructive) {
                    Task { await vm.wipeAllLocalData() }
                }
            } message: {
                Text("Thao tác này xóa toàn bộ ảnh & SQLite lưu tạm trên iPhone (không ảnh hưởng dữ liệu trên MySQL/FTPS).")
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(AppTheme.muted(dark))
            Spacer()
            Text(value)
                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                .foregroundColor(AppTheme.text(dark))
        }
    }
}
