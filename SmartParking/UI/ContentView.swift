import SwiftUI

struct ContentView: View {
    @EnvironmentObject var vm: ParkingViewModel

    private var dark: Bool { vm.config.darkTheme }

    var body: some View {
        ZStack(alignment: .bottom) {
            AppTheme.bg(dark).ignoresSafeArea()

            VStack(spacing: 0) {
                if !vm.isCapturingPhoto {
                    topHeader
                }

                if !vm.config.stationActive {
                    stationPausedView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Group {
                        switch vm.selectedTab {
                        case .history: HistoryView()
                        case .host: HostAdminView()
                        case .gate: GateView()
                        case .storage: StorageView()
                        case .logs: LogsView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            if !vm.isCapturingPhoto && vm.config.stationActive {
                bottomNavBar
                HStack {
                    Spacer()
                    PttOverlayView()
                }
            }

            if !vm.pttIncomingBanner.isEmpty {
                VStack {
                    Text(vm.pttIncomingBanner)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(AppTheme.ok)
                        .clipShape(Capsule())
                        .padding(.top, 92)
                    Spacer()
                }
            }

            if vm.showToast {
                VStack {
                    Text(vm.toastText)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(toastColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(AppTheme.surface(dark))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(toastColor, lineWidth: 1.5))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(radius: 10)
                        .padding(.top, vm.isCapturingPhoto ? 18 : 88)
                        .padding(.horizontal, 18)
                        .onTapGesture { vm.showToast = false }
                    Spacer()
                }
            }

            if let popup = vm.cooldownPopup {
                cooldownOverlay(popup)
            }
        }
        .preferredColorScheme(dark ? .dark : .light)
        .fullScreenCover(item: $vm.qrScanMode) { mode in
            QrScannerSheet(
                mode: mode,
                initialLens: vm.config.cameraLens,
                initialZoom: vm.config.cameraZoom,
                onScan: { code in vm.handleScannedQr(code, mode: mode) },
                onCancel: { vm.qrScanMode = nil }
            )
        }
        .fullScreenCover(item: $vm.zoomPhoto) { target in
            PhotoZoomSheet(target: target) { vm.zoomPhoto = nil }
        }
        .sheet(isPresented: $vm.showMemberLogin) {
            MemberLoginSheet()
        }
        .sheet(isPresented: $vm.showPttSheet) {
            PttSettingsSheet()
        }
        .sheet(isPresented: $vm.showGuideSheet) {
            GuideSheet()
        }
        .alert("Vẫn còn gói chưa đẩy lên Cloud!", isPresented: $vm.showPowerOffPendingAlert) {
            Button("Giữ BẬT để xả nốt", role: .cancel) {}
            Button("Tắt ngay", role: .destructive) { vm.toggleStationPower(force: true) }
        } message: {
            Text("Đang còn \(vm.pendingQueueCount) gói chờ đồng bộ. Nên giữ trạm BẬT cho đến khi Q: 0.")
        }
    }

    private var stationPausedView: some View {
        ScrollView {
            VStack(spacing: 14) {
                SurfaceCard(dark: dark) {
                    VStack(spacing: 14) {
                        Circle()
                            .fill(AppTheme.err.opacity(0.14))
                            .frame(width: 72, height: 72)
                            .overlay(
                                Image(systemName: "power")
                                    .font(.system(size: 32, weight: .bold))
                                    .foregroundColor(AppTheme.err)
                            )
                        Text("Trạm đang tạm dừng")
                            .font(.system(size: 19, weight: .heavy))
                            .foregroundColor(AppTheme.text(dark))
                        Text("Đã khóa toàn bộ tính năng, ngắt tải ảnh, đồng bộ SV/MySQL, FTPS, LAN & BLE để tiết kiệm pin và băng thông.")
                            .font(.system(size: 13))
                            .foregroundColor(AppTheme.muted(dark))
                            .multilineTextAlignment(.center)
                        if vm.pendingQueueCount > 0 {
                            SoftBadge(text: "Còn \(vm.pendingQueueCount) gói chờ đẩy", color: AppTheme.warn)
                        }
                        Button {
                            ScanFeedback.tap()
                            vm.toggleStationPower()
                        } label: {
                            Label("Bật Trạm để làm việc", systemImage: "power")
                                .font(.system(size: 17, weight: .heavy))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity, minHeight: 60)
                                .background(AppTheme.ok)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                        Button {
                            vm.showGuideSheet = true
                        } label: {
                            Text("Xem hướng dẫn sử dụng (HDSD)")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(AppTheme.text(dark))
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(AppTheme.sub(dark))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 48)
        }
    }

    private var toastColor: Color {
        switch vm.toastKind {
        case "ok": return AppTheme.ok
        case "warn": return AppTheme.warn
        case "err": return AppTheme.err
        default: return AppTheme.priLight
        }
    }

    private var topHeader: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                Button {
                    vm.toggleStationPower()
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(vm.config.stationActive ? AppTheme.ok : AppTheme.err)
                            .frame(width: 7, height: 7)
                        Text(vm.config.stationActive ? "BẬT" : "TẮT")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundColor(vm.config.stationActive ? AppTheme.ok : AppTheme.err)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background((vm.config.stationActive ? AppTheme.ok : AppTheme.err).opacity(0.14))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    vm.showMemberLogin = true
                } label: {
                    HStack(spacing: 5) {
                        Text("👤")
                        let shortName = vm.config.deviceName
                            .split(separator: " ")
                            .suffix(2)
                            .joined(separator: " ")
                        Text(shortName.isEmpty ? "Chưa khai tên" : shortName)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(AppTheme.text(dark))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(AppTheme.sub(dark))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    vm.showGuideSheet = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 18))
                        .foregroundColor(AppTheme.muted(dark))
                        .frame(width: 38, height: 38)
                }

                Button {
                    vm.toggleImageQuality()
                } label: {
                    Text(vm.config.imgQualityMode == "hd" ? "HD" : "⚡")
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundColor(AppTheme.priLight)
                        .frame(width: 38, height: 38)
                }

                Button {
                    vm.toggleTheme()
                } label: {
                    Image(systemName: dark ? "sun.max.fill" : "moon.fill")
                        .font(.system(size: 18))
                        .foregroundColor(AppTheme.muted(dark))
                        .frame(width: 38, height: 38)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if vm.usingSvRelay {
                        StatusDotPill(
                            dark: dark,
                            text: vm.apiPingMs > 0 ? "SV: \(vm.apiPingMs)ms" : "SV: OK",
                            dotColor: (vm.apiPingMs <= 0 || vm.apiPingMs <= 500) ? AppTheme.ok : AppTheme.warn
                        ) { Task { await vm.syncAllNow(manual: true) } }
                    }
                    StatusDotPill(
                        dark: dark,
                        text: vm.apiState == "CONNECTED" ? "SQL: OK" : "SQL: Lỗi",
                        dotColor: vm.apiState == "CONNECTED" ? AppTheme.ok : AppTheme.err
                    ) { Task { await vm.syncAllNow(manual: true) } }
                    StatusDotPill(dark: dark, text: vm.ftpOk ? "FTP: OK" : "FTP: ...", dotColor: vm.ftpOk ? AppTheme.ok : AppTheme.warn)
                    StatusDotPill(dark: dark, text: "Q: \(vm.pendingQueueCount)", dotColor: vm.pendingQueueCount > 0 ? AppTheme.warn : AppTheme.ok)
                    if !vm.usingSvRelay && vm.apiPingMs > 0 {
                        StatusDotPill(dark: dark, text: "\(vm.apiPingMs)ms", dotColor: AppTheme.ok)
                    }
                    StatusDotPill(dark: dark, text: "Online: \(vm.onlineUsers)", dotColor: AppTheme.ok)
                    StatusDotPill(dark: dark, text: "iOS 1.0.2", dotColor: AppTheme.shopeeLight)
                    StatusDotPill(dark: dark, text: vm.vnClock, dotColor: AppTheme.priLight)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(AppTheme.surface(dark))
        .overlay(Rectangle().fill(AppTheme.border(dark)).frame(height: 1), alignment: .bottom)
    }

    private var bottomNavBar: some View {
        HStack(alignment: .bottom, spacing: 0) {
            navBtn(tab: .history, icon: "clock.arrow.circlepath", label: "Tra cứu")
            navBtn(tab: .host, icon: "shield.checkerboard", label: "Quản trị", badge: vm.alerts.count)

            // Raised Giant Center Shopee-style "Cổng xe" Orb
            Button {
                ScanFeedback.tap()
                vm.selectedTab = .gate
            } label: {
                VStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .fill(AppTheme.shopeeGradient)
                            .frame(width: 56, height: 56)
                            .shadow(color: AppTheme.shopee.opacity(0.45), radius: 10, y: 4)
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 25, weight: .bold))
                            .foregroundColor(.white)
                    }
                    .padding(.top, -22)
                    Text("Cổng xe")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundColor(vm.selectedTab == .gate ? AppTheme.shopeeLight : AppTheme.text(dark))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 5)
            }
            .buttonStyle(.plain)

            navBtn(tab: .storage, icon: "internaldrive", label: "Bộ nhớ")
            navBtn(tab: .logs, icon: "doc.text", label: "Log lỗi", badge: vm.logErrorCount)
        }
        .padding(.horizontal, 4)
        .padding(.top, 5)
        .background(AppTheme.surface(dark).ignoresSafeArea(edges: .bottom))
        .overlay(Rectangle().fill(AppTheme.border(dark)).frame(height: 1), alignment: .top)
    }

    private func navBtn(tab: AppTab, icon: String, label: String, badge: Int = 0) -> some View {
        let active = vm.selectedTab == tab
        return Button {
            ScanFeedback.tap()
            vm.selectedTab = tab
        } label: {
            VStack(spacing: 3) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: icon)
                        .font(.system(size: 19, weight: active ? .bold : .medium))
                        .foregroundColor(active ? AppTheme.shopeeLight : AppTheme.muted(dark))
                        .frame(width: 44, height: 28)
                        .background(active ? AppTheme.shopee.opacity(0.15) : .clear)
                        .clipShape(Capsule())
                    if badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.system(size: 9.5, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(AppTheme.err)
                            .clipShape(Capsule())
                            .offset(x: 4, y: -2)
                    }
                }
                Text(label)
                    .font(.system(size: 10.5, weight: active ? .bold : .semibold))
                    .foregroundColor(active ? AppTheme.shopeeLight : AppTheme.muted(dark))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 6)
        }
        .buttonStyle(.plain)
    }

    private func cooldownOverlay(_ popup: CooldownPopupState) -> some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()
            VStack(spacing: 14) {
                Text(popup.isHardLocked ? "🔒 THẺ ĐANG BỊ KHÓA" : "⏳ THẺ VỪA QUÉT GẦN ĐÂY")
                    .font(.system(size: 16, weight: .heavy))
                    .foregroundColor(popup.isHardLocked ? AppTheme.err : AppTheme.warn)
                Text(popup.ticketCode)
                    .font(.system(size: 20, weight: .heavy, design: .monospaced))
                    .foregroundColor(AppTheme.priLight)
                Text(popup.reason)
                    .font(.system(size: 13.5))
                    .foregroundColor(AppTheme.text(dark))
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button("⚡ Bỏ qua chờ") {
                        vm.clearCardCooldown(popup.ticketCode)
                    }
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(AppTheme.shopee)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    Button("Đóng") {
                        vm.cooldownPopup = nil
                    }
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(AppTheme.text(dark))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(AppTheme.sub(dark))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(20)
            .background(AppTheme.surface(dark))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(popup.isHardLocked ? AppTheme.err : AppTheme.warn, lineWidth: 2))
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .padding(.horizontal, 24)
        }
    }
}

struct GuideSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Cổng xe nhanh") {
                    Text("Bấm nút tròn cam 'Cổng xe' giữa thanh dưới hoặc 'QUÉT THẺ XE (QR)' để quét thẻ offline. Hoặc nhập 4 số cuối thẻ.")
                }
                Section("Đồng bộ & Bảo mật") {
                    Text("Ưu tiên đẩy qua SV Relay chống nghẽn API, tự dự phòng trực tiếp MySQL + FTPS mã hóa AES-256-GCM (SPENC1) và backup JSON lên /parking_pending khi SQL lỗi.")
                }
                Section("LAN & BLE Mesh") {
                    Text("Trong tab Quản trị, có thể Phát LAN (cổng 5050), Quét tìm Máy chủ PC/Android cùng WiFi (UDP 5051), hoặc bật BLE Mesh đồng bộ ảnh & bộ đàm gần nhau.")
                }
                Section("Bộ đàm PTT & Log lỗi") {
                    Text("Nhấn giữ nút Micro góc phải để nói (tối đa 12s). Log lỗi tự lưu trên RAM và tự xóa sau 15 phút.")
                }
            }
            .navigationTitle("Hướng dẫn sử dụng")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}
