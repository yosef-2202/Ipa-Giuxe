import SwiftUI

struct HostAdminView: View {
    @EnvironmentObject var vm: ParkingViewModel
    @State private var stuckCode: String = ""
    @State private var activeSearch: String = ""
    @State private var activeExpanded: Bool = false
    @State private var priceMode: String = "FREE"
    @State private var priceDayText: String = "5000"
    @State private var priceNightText: String = "10000"
    @State private var stationsExpanded: Bool = false

    // Dialog states
    @State private var showLostDialog: Bool = false
    @State private var lostCodesInput: String = ""
    @State private var lostNoteInput: String = ""
    @State private var showAuditStartDialog: Bool = false
    @State private var showAuditFinishDialog: Bool = false
    @State private var showAuditReportSheet: Bool = false
    @State private var auditBatchInput: String = ""
    @State private var auditPinInput: String = ""
    @State private var auditFinishNote: String = ""
    @State private var auditRevokeMissing: Bool = false
    @State private var manualLanIp: String = ""

    private var dark: Bool { vm.config.darkTheme }

    private var filteredActive: [ParkingSession] {
        let q = activeSearch.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if q.isEmpty { return vm.activeSessions }
        return vm.activeSessions.filter {
            $0.ticketCode.uppercased().contains(q) || $0.plateNumber.uppercased().contains(q)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if !vm.alerts.isEmpty { alertsCard }
                connectionAndBleCard
                stuckTicketCard
                auditManagementCard
                priceConfigCard
                stationsCard
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 118)
        }
        .onAppear {
            priceMode = vm.priceConfig.priceMode
            priceDayText = "\(vm.priceConfig.priceDay)"
            priceNightText = "\(vm.priceConfig.priceNight)"
            manualLanIp = vm.config.clientTargetHostIp
        }
        .alert("🚫 Báo mất & khóa vĩnh viễn thẻ", isPresented: $showLostDialog) {
            TextField("Mã thẻ cách nhau dấu phẩy (VD: 0015, 0022)", text: $lostCodesInput)
            TextField("Ghi chú (tùy chọn)", text: $lostNoteInput)
            Button("Hủy", role: .cancel) {}
            Button("Khóa vĩnh viễn", role: .destructive) {
                let c = lostCodesInput
                let n = lostNoteInput
                lostCodesInput = ""
                lostNoteInput = ""
                Task { await vm.hostReportLostTickets(rawInput: c, note: n) }
            }
        }
        .alert("📦 Mở đợt kiểm kê mới", isPresented: $showAuditStartDialog) {
            TextField("Tên đợt kiểm kê", text: $auditBatchInput)
            TextField("Mã PIN 4 số", text: $auditPinInput).keyboardType(.numberPad)
            Button("Hủy", role: .cancel) {}
            Button("Mở kiểm kê") {
                let b = auditBatchInput.isEmpty ? "Kiểm kê \(VnTime.todayStr())" : auditBatchInput
                let p = auditPinInput
                auditPinInput = ""
                Task { _ = await vm.hostToggleAudit(enable: true, resetNew: true, batchName: b, pin: p) }
            }
        }
        .alert("✅ Chốt sổ kiểm kê", isPresented: $showAuditFinishDialog) {
            TextField("Ghi chú chốt sổ", text: $auditFinishNote)
            TextField("Mã PIN 4 số", text: $auditPinInput).keyboardType(.numberPad)
            Button("Hủy", role: .cancel) {}
            Button("Chốt sổ") {
                let n = auditFinishNote
                let p = auditPinInput
                let rev = auditRevokeMissing
                auditPinInput = ""
                Task { _ = await vm.hostFinishAudit(note: n, revokeMissing: rev, pin: p) }
            }
        }
        .sheet(isPresented: $showAuditReportSheet) {
            AuditReportSheet()
        }
    }

    private var alertsCard: some View {
        SurfaceCard(dark: dark, accent: AppTheme.err) {
            Text("🚨 Thẻ đang tạm khóa (\(vm.alerts.count))")
                .font(.system(size: 14.5, weight: .heavy))
                .foregroundColor(AppTheme.err)
            ForEach(vm.alerts.prefix(12)) { al in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(al.ticketCode) • \(al.alertType)")
                        .font(.system(size: 12.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(AppTheme.priLight)
                    Text(al.message)
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.text(dark))
                    HStack(spacing: 8) {
                        Button("Mở khóa") {
                            Task { await vm.hostResolveAlert(alertId: al.id, decision: "APPROVED", ticketCode: al.ticketCode) }
                        }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(AppTheme.ok)
                        .clipShape(RoundedRectangle(cornerRadius: 9))

                        Button("Bỏ qua") {
                            Task { await vm.hostResolveAlert(alertId: al.id, decision: "DISMISSED", ticketCode: al.ticketCode) }
                        }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(AppTheme.text(dark))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(AppTheme.sub(dark))
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                }
                .padding(10)
                .background(AppTheme.surface(dark))
                .clipShape(RoundedRectangle(cornerRadius: 11))
            }
        }
    }

    private var connectionAndBleCard: some View {
        SurfaceCard(dark: dark, accent: AppTheme.priLight.opacity(0.6)) {
            HStack {
                Text("🔗 LAN & BLE Mesh")
                    .font(.system(size: 14.5, weight: .heavy))
                    .foregroundColor(AppTheme.text(dark))
                Spacer()
                SoftBadge(
                    text: vm.config.appRole == "CLIENT" ? "Máy con LAN" : (vm.config.hostLanEnabled ? "Máy chủ LAN" : (vm.usingSvRelay ? "SV Relay" : "Độc lập")),
                    color: AppTheme.ok
                )
            }

            HStack(spacing: 6) {
                roleButton("☁️ Độc lập", active: vm.config.appRole == "HOST" && !vm.config.hostLanEnabled) {
                    vm.switchToIndependentMode()
                }
                roleButton("📡 Phát LAN", active: vm.config.appRole == "HOST" && vm.config.hostLanEnabled) {
                    vm.toggleHostLanServer(true)
                }
                roleButton("📷 Máy con", active: vm.config.appRole == "CLIENT") {
                    vm.qrScanMode = .lanPair
                }
            }

            if vm.config.appRole == "HOST" && vm.config.hostLanEnabled {
                let ip = vm.localWiFiIp.isEmpty ? "Chưa có WiFi" : vm.localWiFiIp
                let joinUrl = "http://\(ip):\(vm.config.hostLanPort)"
                VStack(spacing: 8) {
                    if !vm.localWiFiIp.isEmpty {
                        QrCodeView(text: joinUrl, size: 150)
                    }
                    Text("Địa chỉ LAN Host: \(joinUrl)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(AppTheme.priLight)

                    if !vm.pendingLanRequests.isEmpty {
                        Text("Yêu cầu chờ duyệt (\(vm.pendingLanRequests.count))")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(AppTheme.warn)
                        ForEach(vm.pendingLanRequests) { req in
                            HStack {
                                Text("\(req.deviceName) (\(req.ip))")
                                    .font(.system(size: 12))
                                Spacer()
                                Button("Duyệt") { vm.approveLanClient(req.clientId) }
                                    .font(.system(size: 11.5, weight: .bold)).foregroundColor(AppTheme.ok)
                                Button("Từ chối") { vm.rejectLanClient(req.clientId) }
                                    .font(.system(size: 11.5, weight: .bold)).foregroundColor(AppTheme.err)
                            }
                            .padding(8).background(AppTheme.sub(dark)).clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }

                    if !vm.connectedLanClients.isEmpty {
                        ForEach(vm.connectedLanClients) { cli in
                            HStack {
                                Text("🟢 \(cli.deviceName) (\(cli.ip))")
                                    .font(.system(size: 12))
                                Spacer()
                                Button("Ngắt") { vm.kickLanClient(cli.clientId) }
                                    .font(.system(size: 11.5, weight: .bold)).foregroundColor(AppTheme.err)
                            }
                            .padding(8).background(AppTheme.sub(dark)).clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }

            if vm.config.appRole == "CLIENT" || !vm.discoveredHosts.isEmpty {
                HStack(spacing: 8) {
                    TextField("IP Host (VD: 192.168.1.5)", text: $manualLanIp)
                        .padding(8)
                        .background(AppTheme.sub(dark))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Button("🔍 Quét WiFi") { vm.startLanHostScan() }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(AppTheme.pri)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                ForEach(vm.discoveredHosts) { h in
                    Button {
                        Task { await vm.connectToDiscoveredHost(h) }
                    } label: {
                        HStack {
                            Text("\(h.isPc ? "🖥" : "📱") \(h.deviceName) • \(h.ip):\(h.port)")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(AppTheme.priLight)
                            Spacer()
                            SoftBadge(text: "Nối", color: AppTheme.ok)
                        }
                        .padding(8).background(AppTheme.sub(dark)).clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("🔵 Bluetooth BLE Mesh (\(vm.blePeers.count) máy gần)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(AppTheme.text(dark))
                    Text(vm.config.stationActive ? vm.bleStatusText : "Đang tắt (tự bật khi trạm Online)")
                        .font(.system(size: 11))
                        .foregroundColor(AppTheme.muted(dark))
                }
                Spacer()
                SoftBadge(
                    text: vm.config.stationActive ? "Tự động" : "Đang tắt",
                    color: vm.config.stationActive ? AppTheme.ok : AppTheme.muted(dark)
                )
            }
        }
    }

    private func roleButton(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(active ? .white : AppTheme.text(dark))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(active ? AppTheme.shopee : AppTheme.sub(dark))
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private var stuckTicketCard: some View {
        SurfaceCard(dark: dark, accent: AppTheme.warn.opacity(0.6)) {
            HStack {
                Text("🔓 Xử lý thẻ kẹt & Xe đang gửi")
                    .font(.system(size: 14.5, weight: .heavy))
                    .foregroundColor(AppTheme.warn)
                Spacer()
                Button(activeExpanded ? "Thu gọn" : "Mở rộng") {
                    withAnimation { activeExpanded.toggle() }
                }
                .font(.system(size: 11.5, weight: .bold))
                .foregroundColor(AppTheme.priLight)
            }

            TextField("Nhập 4 số thẻ bị kẹt (VD: 0015)", text: $stuckCode)
                .keyboardType(.numberPad)
                .padding(10)
                .background(AppTheme.sub(dark))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 6) {
                Button("✅ Chốt ra") {
                    let c = stuckCode; stuckCode = ""
                    Task { await vm.resolveOutStuckTicket(c) }
                }
                .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(AppTheme.ok).clipShape(RoundedRectangle(cornerRadius: 9))

                Button("🔓 Gỡ kẹt") {
                    let c = stuckCode; stuckCode = ""
                    Task { await vm.unlockStuckTicket(c) }
                }
                .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(AppTheme.warn).clipShape(RoundedRectangle(cornerRadius: 9))

                Button("⚡ Bỏ chờ") {
                    let c = stuckCode; stuckCode = ""
                    vm.clearCardCooldown(c)
                }
                .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(AppTheme.pri).clipShape(RoundedRectangle(cornerRadius: 9))
            }
            .disabled(stuckCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            HStack(spacing: 8) {
                Button("☁️ FTP → SQL") {
                    Task { await vm.restoreFtpPendingToSql() }
                }
                .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(AppTheme.pur).clipShape(RoundedRectangle(cornerRadius: 9))

                Button("🚫 Báo mất thẻ") {
                    showLostDialog = true
                }
                .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(AppTheme.err).clipShape(RoundedRectangle(cornerRadius: 9))
            }

            if activeExpanded {
                TextField("Tìm trong xe đang gửi...", text: $activeSearch)
                    .padding(8).background(AppTheme.sub(dark)).clipShape(RoundedRectangle(cornerRadius: 8))
                ForEach(filteredActive.prefix(20)) { s in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.ticketCode).font(.system(size: 12.5, weight: .heavy, design: .monospaced)).foregroundColor(AppTheme.priLight)
                            Text("\(s.plateNumber.isEmpty ? "Chưa biển" : s.plateNumber) • \(s.timeIn)").font(.system(size: 11)).foregroundColor(AppTheme.muted(dark))
                        }
                        Spacer()
                        Button("Ra") { Task { await vm.resolveOutStuckTicket(s.ticketCode) } }
                            .font(.system(size: 11.5, weight: .bold)).foregroundColor(AppTheme.ok)
                        Button("Gỡ") { Task { await vm.unlockStuckTicket(s.ticketCode) } }
                            .font(.system(size: 11.5, weight: .bold)).foregroundColor(AppTheme.warn)
                    }
                    .padding(8).background(AppTheme.sub(dark)).clipShape(RoundedRectangle(cornerRadius: 9))
                }
            }
        }
    }

    private var auditManagementCard: some View {
        SurfaceCard(dark: dark, accent: AppTheme.pur.opacity(0.65)) {
            HStack {
                Text("📦 Quản lý Kiểm kê thẻ")
                    .font(.system(size: 14.5, weight: .heavy))
                    .foregroundColor(AppTheme.pur)
                Spacer()
                SoftBadge(text: vm.auditInfo.auditEnabled == 1 ? "ĐANG MỞ" : "ĐÃ ĐÓNG", color: vm.auditInfo.auditEnabled == 1 ? AppTheme.ok : AppTheme.muted(dark))
            }
            Text("Tiến độ: \(vm.auditInfo.scannedCount) / \(vm.auditInfo.expectedTotal) thẻ")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(AppTheme.text(dark))

            Toggle("Thu hồi thẻ thiếu khi chốt sổ", isOn: $auditRevokeMissing)
                .font(.system(size: 12))
                .tint(AppTheme.err)

            HStack(spacing: 6) {
                Button("Mở đợt") {
                    auditBatchInput = "Kiểm kê \(VnTime.todayStr())"
                    showAuditStartDialog = true
                }
                .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(AppTheme.pur).clipShape(RoundedRectangle(cornerRadius: 9))

                Button("Chốt sổ") { showAuditFinishDialog = true }
                    .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 9)
                    .background(AppTheme.ok).clipShape(RoundedRectangle(cornerRadius: 9))

                Button("📊 Báo cáo") {
                    showAuditReportSheet = true
                    Task { await vm.fetchAuditReport() }
                }
                .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(AppTheme.pri).clipShape(RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    private var priceConfigCard: some View {
        SurfaceCard(dark: dark) {
            Text("💰 Bảng giá vé")
                .font(.system(size: 14.5, weight: .heavy))
                .foregroundColor(AppTheme.text(dark))
            Picker("Chế độ", selection: $priceMode) {
                Text("Miễn phí").tag("FREE")
                Text("Thu phí").tag("PAID")
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Giá ngày (đ)").font(.system(size: 11.5)).foregroundColor(AppTheme.muted(dark))
                    TextField("5000", text: $priceDayText)
                        .keyboardType(.numberPad).padding(9)
                        .background(AppTheme.sub(dark)).clipShape(RoundedRectangle(cornerRadius: 10))
                        .disabled(priceMode == "FREE")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Giá đêm (đ)").font(.system(size: 11.5)).foregroundColor(AppTheme.muted(dark))
                    TextField("10000", text: $priceNightText)
                        .keyboardType(.numberPad).padding(9)
                        .background(AppTheme.sub(dark)).clipShape(RoundedRectangle(cornerRadius: 10))
                        .disabled(priceMode == "FREE")
                }
            }

            Button {
                let d = Int(priceDayText) ?? 5000
                let n = Int(priceNightText) ?? 10000
                Task { await vm.savePriceConfig(mode: priceMode, day: d, night: n) }
            } label: {
                Text("💾 Lưu bảng giá lên MySQL")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(AppTheme.pri).clipShape(RoundedRectangle(cornerRadius: 11))
            }
        }
    }

    private var stationsCard: some View {
        SurfaceCard(dark: dark) {
            Button {
                withAnimation { stationsExpanded.toggle() }
            } label: {
                HStack {
                    Text("📡 Danh sách trạm (\(vm.stations.count))")
                        .font(.system(size: 14.5, weight: .heavy))
                        .foregroundColor(AppTheme.text(dark))
                    Spacer()
                    Image(systemName: stationsExpanded ? "chevron.up" : "chevron.down")
                        .foregroundColor(AppTheme.muted(dark))
                }
            }
            .buttonStyle(.plain)

            if stationsExpanded {
                ForEach(vm.stations) { st in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(st.deviceName) (\(st.stationId))")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundColor(AppTheme.text(dark))
                            Text("v\(st.appVersion) • \(st.onlineUsers) online • \(st.activeInCount) xe")
                                .font(.system(size: 11))
                                .foregroundColor(AppTheme.muted(dark))
                        }
                        Spacer()
                        SoftBadge(text: st.liveStatus, color: st.liveStatus.uppercased().contains("ON") ? AppTheme.ok : AppTheme.muted(dark))
                    }
                    .padding(9).background(AppTheme.sub(dark)).clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }
}

struct AuditReportSheet: View {
    @EnvironmentObject var vm: ParkingViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let r = vm.auditReport {
                    if !r.ok {
                        Text(r.error).foregroundColor(AppTheme.err)
                    } else {
                        Section("Tổng quan") {
                            Text("Đợt: \(r.auditBatchName)")
                            Text("Đã quét: \(r.scannedCount) / \(r.expectedTotal)")
                            Text("Thiếu: \(r.missingCount) thẻ").foregroundColor(r.missingCount > 0 ? AppTheme.err : AppTheme.ok)
                        }
                        if !r.missingTickets.isEmpty {
                            Section("Danh sách thẻ thiếu (\(r.missingTickets.count))") {
                                ForEach(r.missingTickets, id: \.self) { tc in
                                    Text(tc).font(.system(size: 13, weight: .bold, design: .monospaced))
                                }
                            }
                        }
                        if !r.history.isEmpty {
                            Section("Lịch sử các đợt kiểm kê") {
                                ForEach(r.history) { h in
                                    VStack(alignment: .leading) {
                                        Text(h.batchName).bold()
                                        Text("\(h.scannedCount)/\(h.expectedTotal) • Thiếu \(h.missingCount) • \(h.timeText)")
                                            .font(.caption).foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    ProgressView("Đang tải báo cáo...")
                }
            }
            .navigationTitle("Báo cáo kiểm kê")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}
