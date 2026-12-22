import SwiftUI
import UIKit

struct GateView: View {
    @EnvironmentObject var vm: ParkingViewModel
    @State private var manualCode: String = ""
    @State private var plateInput: String = ""
    @State private var showAuditPinAlert: Bool = false
    @State private var auditPinInput: String = ""
    @StateObject private var inCam = CameraController()
    @StateObject private var outCam = CameraController()

    private var dark: Bool { vm.config.darkTheme }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if vm.gateMode == "IN" {
                    checkInPanel
                } else if vm.gateMode == "OUT" {
                    checkOutPanel
                } else {
                    idleContent
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, vm.isCapturingPhoto ? 24 : 118)
        }
        .alert("Nhập mã PIN Kiểm kê (4 số)", isPresented: $showAuditPinAlert) {
            TextField("PIN 4 số", text: $auditPinInput)
                .keyboardType(.numberPad)
            Button("Hủy", role: .cancel) { auditPinInput = "" }
            Button("Xác nhận") {
                let p = auditPinInput
                auditPinInput = ""
                Task {
                    let (ok, err) = await vm.verifyAuditPin(p)
                    if ok {
                        vm.localAuditActive = true
                    } else {
                        vm.toast("⛔ \(err)", kind: "err")
                    }
                }
            }
        }
    }

    private func promptEnterAuditWithPin() {
        if !vm.cachedValidAuditPin.isEmpty {
            vm.localAuditActive = true
            return
        }
        auditPinInput = ""
        showAuditPinAlert = true
    }

    private var idleContent: some View {
        VStack(spacing: 12) {
            if vm.localAuditActive {
                auditCard
            } else if vm.auditInfo.auditEnabled == 1 {
                SurfaceCard(dark: dark, accent: AppTheme.pur) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("📦 Đợt kiểm kê đang mở (\(vm.auditInfo.scannedCount)/\(vm.auditInfo.expectedTotal))")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(AppTheme.pur)
                            Text("Vẫn quét xe vào/ra bình thường")
                                .font(.system(size: 11.5))
                                .foregroundColor(AppTheme.muted(dark))
                        }
                        Spacer()
                        Button("Vào") { promptEnterAuditWithPin() }
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(AppTheme.pur)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }

            // Card 1 (TOP — Shopee style): Giant Orange QR Scan Hero + 4-digit Input
            SurfaceCard(dark: dark, accent: AppTheme.shopee.opacity(0.45)) {
                HStack {
                    HStack(spacing: 10) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(AppTheme.shopeeLight)
                            .frame(width: 36, height: 36)
                            .background(AppTheme.shopee.opacity(0.16))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Cổng kiểm soát xe")
                                .font(.system(size: 15, weight: .heavy))
                                .foregroundColor(AppTheme.text(dark))
                            Text("Chạm nút cam để quét QR hoặc nhập 4 số thẻ")
                                .font(.system(size: 11.5))
                                .foregroundColor(AppTheme.muted(dark))
                        }
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { vm.localAuditActive },
                        set: { wantOn in
                            if wantOn { promptEnterAuditWithPin() } else { vm.localAuditActive = false }
                        }
                    ))
                    .labelsHidden()
                    .tint(AppTheme.pur)
                }

                Button {
                    ScanFeedback.tap()
                    vm.qrScanMode = .gate
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 32, weight: .bold))
                            .foregroundColor(.white)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("QUÉT THẺ XE (QR)")
                                .font(.system(size: 16, weight: .heavy))
                                .foregroundColor(.white)
                            Text("Chạm để quét Vào hoặc Ra ngay")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white.opacity(0.9))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 84)
                    .background(AppTheme.shopeeGradient)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .shadow(color: AppTheme.shopee.opacity(0.36), radius: 10, y: 4)
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    TextField("Nhập 4 số thẻ (VD: 0001)", text: $manualCode)
                        .keyboardType(.numberPad)
                        .font(.system(size: 14.5, weight: .bold))
                        .padding(.horizontal, 12)
                        .frame(height: 46)
                        .background(AppTheme.sub(dark))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.border(dark), lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .onSubmit { submitManual() }

                    Button {
                        submitManual()
                    } label: {
                        Text("Kiểm tra")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 46)
                            .background(AppTheme.shopeeGradient)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }

            // Card 2: Compact 3 KPI tiles + Sync button
            SurfaceCard(dark: dark) {
                HStack(spacing: 8) {
                    MetricTile(dark: dark, label: "Đang gửi", value: "\(vm.activeSessions.count) xe", valueColor: AppTheme.priLight)
                    MetricTile(dark: dark, label: "Chờ đẩy", value: "\(vm.pendingQueueCount) gói", valueColor: vm.pendingQueueCount > 0 ? AppTheme.warn : AppTheme.ok)
                    MetricTile(dark: dark, label: "Giá vé", value: vm.priceConfig.priceMode == "FREE" ? "Miễn phí" : VnTime.formatVnd(vm.priceConfig.priceDay), valueColor: vm.priceConfig.priceMode == "FREE" ? AppTheme.ok : AppTheme.text(dark))
                }
                HStack {
                    Text("\(vm.config.stationId) • \(vm.whitelistCount) thẻ")
                        .font(.system(size: 11.5))
                        .foregroundColor(AppTheme.muted(dark))
                    Spacer()
                    Button {
                        Task { await vm.syncAllNow(manual: true) }
                    } label: {
                        HStack(spacing: 4) {
                            if vm.isSyncing { ProgressView().scaleEffect(0.75) }
                            Text(vm.isSyncing ? "Đang đồng bộ..." : "Đồng bộ ngay")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(AppTheme.priLight)
                        }
                    }
                }
            }

            // Card 3: Quick Active List
            SurfaceCard(dark: dark) {
                HStack {
                    Text(vm.activeSessions.isEmpty ? "Bãi xe đang trống" : "Xe đang gửi mới nhất")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(AppTheme.text(dark))
                    Spacer()
                    Text("\(vm.activeSessions.count) xe")
                        .font(.system(size: 11.5))
                        .foregroundColor(AppTheme.muted(dark))
                }
                if vm.activeSessions.isEmpty {
                    Text("Quét mã QR hoặc nhập 4 số thẻ ở trên để bắt đầu.")
                        .font(.system(size: 12.5))
                        .foregroundColor(AppTheme.muted(dark))
                        .padding(.vertical, 6)
                } else {
                    ForEach(vm.activeSessions.prefix(5)) { s in
                        Button {
                            Task { await vm.checkTicket(s.ticketCode) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.ticketCode)
                                        .font(.system(size: 13.5, weight: .heavy, design: .monospaced))
                                        .foregroundColor(AppTheme.priLight)
                                    Text("\(s.plateNumber.isEmpty ? "Chưa có biển" : s.plateNumber) • \(s.timeIn)")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(AppTheme.muted(dark))
                                }
                                Spacer()
                                SoftBadge(text: "Cho ra", color: AppTheme.warn)
                            }
                            .padding(10)
                            .background(AppTheme.sub(dark))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var auditCard: some View {
        SurfaceCard(dark: dark, accent: AppTheme.pur) {
            HStack {
                Text("📦 Chế độ Kiểm kê thẻ")
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundColor(AppTheme.pur)
                Spacer()
                Button("Thoát") { vm.localAuditActive = false }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(AppTheme.err)
            }
            Text("Đã quét: \(vm.auditInfo.scannedCount) / \(vm.auditInfo.expectedTotal) thẻ")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(AppTheme.text(dark))
            Button {
                vm.qrScanMode = .audit
            } label: {
                Label("QUÉT KIỂM KÊ", systemImage: "barcode.viewfinder")
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(AppTheme.pur)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            if !vm.auditRecentCodes.isEmpty {
                Text("Vừa quét: \(vm.auditRecentCodes.prefix(6).joined(separator: ", "))")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(AppTheme.muted(dark))
            }
        }
    }

    private var checkInPanel: some View {
        SurfaceCard(dark: dark, accent: AppTheme.ok) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("XE VÀO BÃI")
                        .font(.system(size: 16, weight: .heavy))
                        .foregroundColor(AppTheme.ok)
                    Text(vm.pendingInCode)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(AppTheme.priLight)
                }
                Spacer()
                Button("✕ Hủy") {
                    inCam.stop()
                    plateInput = ""
                    vm.cancelGatePanel(mode: "IN")
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(AppTheme.text(dark))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(AppTheme.sub(dark))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            ZStack(alignment: .topTrailing) {
                LiveCameraPreview(session: inCam.session)
                    .aspectRatio(vm.config.cameraOrientation == "landscape" ? 4.0/3.0 : 3.0/4.0, contentMode: .fit)
                    .frame(maxHeight: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                HStack(spacing: 6) {
                    Button {
                        let next = inCam.cycleLens()
                        vm.saveCameraPrefs(lens: next)
                    } label: {
                        Text("🎥 Cam")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.65))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    Button {
                        inCam.toggleTorch()
                    } label: {
                        Text(inCam.torchOn ? "💡" : "🔦")
                            .font(.system(size: 13))
                            .padding(6)
                            .background(Color.black.opacity(0.65))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(8)
            }

            TextField("Biển số xe (tùy chọn)...", text: $plateInput)
                .textInputAutocapitalization(.characters)
                .padding(12)
                .background(AppTheme.sub(dark))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.border(dark), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 12))

            Button {
                inCam.capturePhoto { img in
                    let finalImg = img ?? UIImage()
                    inCam.stop()
                    let p = plateInput
                    plateInput = ""
                    Task { await vm.confirmVehicleIn(plate: p, capturedImage: finalImg) }
                }
            } label: {
                Text("✅ XÁC NHẬN XE VÀO")
                    .font(.system(size: 16, weight: .heavy))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(AppTheme.ok)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(vm.isSubmittingGate)

            Button {
                inCam.capturePhoto { img in
                    let finalImg = img ?? UIImage()
                    inCam.stop()
                    let p = plateInput
                    plateInput = ""
                    Task { await vm.forceOutOffline(plate: p, capturedImage: finalImg) }
                }
            } label: {
                Text("⚠️ Kẹt phiếu: Cho xe ra khẩn cấp")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(AppTheme.err)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.err.opacity(0.6), lineWidth: 1))
            }
            .disabled(vm.isSubmittingGate)
        }
        .onAppear {
            inCam.configure(enableQr: false, lens: vm.config.cameraLens, zoom: vm.config.cameraZoom)
        }
        .onDisappear { inCam.stop() }
    }

    private var checkOutPanel: some View {
        SurfaceCard(dark: dark, accent: AppTheme.warn) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("ĐỐI CHIẾU CHO XE RA")
                        .font(.system(size: 16, weight: .heavy))
                        .foregroundColor(AppTheme.warn)
                    Text(vm.preparedOutSession?.ticketCode ?? "---")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(AppTheme.priLight)
                }
                Spacer()
                Button("✕ Hủy") {
                    outCam.stop()
                    vm.cancelGatePanel(mode: "OUT")
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(AppTheme.text(dark))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(AppTheme.sub(dark))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 8) {
                MetricTile(dark: dark, label: "Giờ vào", value: vm.preparedOutSession?.timeIn ?? "--:--")
                MetricTile(dark: dark, label: "Số tiền thu", value: VnTime.formatVnd(vm.preparedOutFee), valueColor: AppTheme.ok)
            }

            HStack(spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    if let imgIn = vm.preparedOutInImage {
                        Image(uiImage: imgIn)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, minHeight: 210, maxHeight: 260)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .onTapGesture {
                                if let s = vm.preparedOutSession {
                                    vm.zoomPhoto = ZoomPhotoTarget(title: "Ảnh VÀO — \(s.ticketCode)", relPath: s.imgIn, image: imgIn)
                                }
                            }
                    } else {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.black.opacity(0.6))
                            .frame(minHeight: 210, maxHeight: 260)
                            .overlay(ProgressView("Ảnh vào...").tint(.white).foregroundColor(.white))
                    }
                    Text("Ảnh vào")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(AppTheme.pri.opacity(0.88))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(6)
                }

                ZStack(alignment: .bottomLeading) {
                    LiveCameraPreview(session: outCam.session)
                        .frame(maxWidth: .infinity, minHeight: 210, maxHeight: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    Text("Cam ra")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(AppTheme.ok.opacity(0.88))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(6)
                }
            }

            Button {
                outCam.capturePhoto { img in
                    let finalImg = img ?? UIImage()
                    outCam.stop()
                    Task { await vm.confirmVehicleOut(capturedImage: finalImg) }
                }
            } label: {
                Text("✅ XÁC NHẬN CHO XE RA")
                    .font(.system(size: 16, weight: .heavy))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(AppTheme.ok)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(vm.isSubmittingGate)
        }
        .onAppear {
            outCam.configure(enableQr: false, lens: vm.config.cameraLens, zoom: vm.config.cameraZoom)
        }
        .onDisappear { outCam.stop() }
    }

    private func submitManual() {
        let code = manualCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if code.isEmpty { return }
        manualCode = ""
        Task { await vm.checkTicket(code) }
    }
}
